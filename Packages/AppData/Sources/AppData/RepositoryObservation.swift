// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore
import Synchronization
public enum RepositoryUpdate: Equatable, Sendable { case invalidated, failed(AppFailure) }

/// Logical event domains routed by `NativeUpdateSource` so an update in one subsystem
/// (e.g., an incoming chat message) does not wake unrelated observers (e.g., CallKit / call history).
public enum ObservationDomain: Hashable, CaseIterable, Sendable {
    case conversations
    case messages
    case calls
    case contacts
    case mlsGroups
    case avatars
    case agents
    case tasks
    case cards
    case backup
    case account
}

/// Topic-scoped signal classified from an incoming SDK event frame.
public enum UpdateSignal: Equatable, Sendable {
    case conversations(conversationID: String?)
    case messages(conversationID: String?)
    case calls
    case contacts
    case mlsGroups
    case avatars
    case agents
    case tasks
    case cards
    case backup
    case account
    case resyncAll
}

/// Subscription interest registered by an observer on `NativeUpdateSource`.
public struct ObservationFilter: Equatable, Sendable {
    public let domains: Set<ObservationDomain>
    /// Optional conversation scope for `.messages` and `.conversations` signals.
    /// When set, frames carrying a different `conversation_id` do not wake this observer.
    public let conversationID: String?

    public static let all = ObservationFilter(domains: Set(ObservationDomain.allCases))
    public static let none = ObservationFilter(domains: [])

    public init(domains: Set<ObservationDomain>, conversationID: String? = nil) {
        self.domains = domains
        self.conversationID = conversationID
    }

    public func matches(_ signal: UpdateSignal) -> Bool {
        switch signal {
        case .resyncAll:
            return !domains.isEmpty
        case .messages(let target):
            guard domains.contains(.messages) || domains.contains(.conversations) else { return false }
            if let conversationID, let target, conversationID != target { return false }
            return true
        case .conversations(let target):
            guard domains.contains(.conversations) || domains.contains(.messages) else { return false }
            if let conversationID, let target, conversationID != target { return false }
            return true
        case .calls:
            return domains.contains(.calls)
        case .contacts:
            return domains.contains(.contacts) || domains.contains(.conversations)
        case .mlsGroups:
            return domains.contains(.mlsGroups) || domains.contains(.conversations)
        case .avatars:
            return domains.contains(.avatars) || domains.contains(.conversations) || domains.contains(.contacts)
        case .agents:
            return domains.contains(.agents)
        case .tasks:
            return domains.contains(.tasks)
        case .cards:
            return domains.contains(.cards)
        case .backup:
            return domains.contains(.backup)
        case .account:
            return domains.contains(.account)
        }
    }
}
/// A live `message.transient` frame (for example a typing indicator), delivered only to observers that
/// asked for transient frames. `body` is the frame body as JSON bytes; transient frames are never replayed.
public struct TransientFrame: Equatable, Sendable {
    public let topic: String
    public let body: Data
    public init(topic: String, body: Data) { self.topic = topic; self.body = body }
}
/// The body of a payload-carrying account event (`contact.identity_changed`, `conversation.devices_changed`),
/// delivered only to observers that asked for event frames. `body` is the frame body as JSON bytes. The body is
/// handed to the parser and never logged.
public struct EventFrame: Equatable, Sendable {
    public let topic: String
    public let body: Data
    public init(topic: String, body: Data) { self.topic = topic; self.body = body }
}
/// Typed body of a `conversation.send.changed` event for asynchronous sends.
/// Never logged: carries conversation, operation, client message, and message identifiers.
public struct SendChangedEvent: Equatable, Sendable {
    public let operationID: String?
    public let clientMessageID: String?
    public let conversationID: String
    public let deliveryState: SendOutcome.State
    public let messageID: String?
    public let reason: String?
    public let errorCode: String?
    public init(operationID: String? = nil, clientMessageID: String? = nil, conversationID: String,
                deliveryState: SendOutcome.State, messageID: String? = nil, reason: String? = nil, errorCode: String? = nil) {
        self.operationID = operationID
        self.clientMessageID = clientMessageID
        self.conversationID = conversationID
        self.deliveryState = deliveryState
        self.messageID = messageID
        self.reason = reason
        self.errorCode = errorCode
    }
    public static func parse(_ body: JSONValue) -> SendChangedEvent? {
        guard let conversationID = NativeChatRepository.optionalToken(body["conversation_id"], maxBytes: 256),
              let deliveryState = body["delivery_state"]?.string.flatMap(SendOutcome.State.init(rawValue:)) else {
            return nil
        }
        let operationID = NativeChatRepository.optionalToken(body["operation_id"], maxBytes: 256)
        let clientMessageID = NativeChatRepository.optionalToken(body["client_message_id"], maxBytes: 256)
        guard operationID != nil || clientMessageID != nil else { return nil }
        let messageID = NativeChatRepository.optionalToken(body["message_id"], maxBytes: 65_536)
        if deliveryState == .submitted, messageID == nil { return nil }
        let reason = NativeChatRepository.optionalToken(body["reason"], maxBytes: 256)
        let errorCode = NativeChatRepository.errorCode(from: body)
        return SendChangedEvent(
            operationID: operationID,
            clientMessageID: clientMessageID,
            conversationID: conversationID,
            deliveryState: deliveryState,
            messageID: messageID,
            reason: reason,
            errorCode: errorCode
        )
    }
    /// Maps an async failure `error_code` into a terminal, user-retryable `AppFailure` without
    /// triggering automatic retry backoff storms.
    public static func failure(for errorCode: String?) -> AppFailure {
        guard let code = errorCode, !code.isEmpty else {
            return .unavailableResource("chat.send.deliveryFailed")
        }
        if code == "ContactRequestPending" || code == "contact_request_pending" {
            return .typedRefusal("contact_request_pending")
        }
        if code == "expired" || code == "not_connected" || code == "home_unpinned"
            || code == "home_profile_stale" || code == "home_profile_missing"
            || MediaRefusal.known.contains(code) {
            return .typedRefusal(code)
        }
        return .sdkReason(code)
    }
}
/// One logical observer of account invalidations. Any number may be live at once; `stop()` is idempotent
/// and returns after the shared native subscription has stopped if this was its last observer.
public final class RepositoryObservation: Sendable {
    public let stream: AsyncStream<RepositoryUpdate>
    /// Transient frames; `nil` unless the observer asked for them. It finishes with `stream`.
    public let transient: AsyncStream<TransientFrame>?
    /// Payload frames of the identity topics; `nil` unless the observer asked for them. It finishes with `stream`.
    public let events: AsyncStream<EventFrame>?
    private let onStop: @Sendable () async -> Void
    private let stopCalled = Mutex(false)
    public init(failure: AppFailure) { onStop = {}; transient = nil; events = nil; stream = AsyncStream { $0.yield(.failed(failure)); $0.finish() } }
    public init(stream: AsyncStream<RepositoryUpdate>, transient: AsyncStream<TransientFrame>? = nil, events: AsyncStream<EventFrame>? = nil, onStop: @escaping @Sendable () async -> Void = {}) { self.onStop = onStop; self.stream = stream; self.transient = transient; self.events = events }
    public func stop() async { let call = stopCalled.withLock { value in let old = value; value = true; return !old }; if call { await onStop() } }
}
/// Shared event fan-out: one native subscription per active scope (an account, or the daemon-scoped
/// backup job stream used before any account exists), multicast to every observer.
/// The subscription opens with the first observer and stops with the last. A queue overflow, lag
/// notification or byte-credit exhaustion (`resyncRequired`) resubscribes automatically and tells every
/// observer to reload (`.invalidated`). A subscription the SDK closed without being asked (`closed`, or a
/// stream that simply ended) is not terminal either: the SDK can drop an unread subscription with a large
/// backlog without a preceding lag notice, so the hub opens a fresh one from the head with a bounded backoff
/// and every observer reloads. That never locks an account.
/// A terminal close from the core (`SubscriptionTerminated`: the account locked, or a permission check failed) is
/// neither: no backoff reopens it; the scope stays closed with its observers registered, the locked account is
/// reported on `terminations()`, and a fresh subscription opens only once `unlocked(account:)` names that account.
/// Any other failure is broadcast as `.failed` and ends all observers.
/// Observing a different scope ends the previous scope's observers before the new subscription opens.
/// Whether one `unattended` call holds a count of `detached`.
final class LeaseMark: Sendable { let flag = Mutex(false) }
public actor NativeUpdateSource {
    /// What one native subscription covers.
    enum Scope: Equatable, Sendable {
        case account(String)
        /// The SDK's daemon-scoped job stream (`account.backup.job.changed`, no account). Opening it with
        /// `attended_frontend` marks this connection attended, which backup jobs require (`bus/backup_jobs/stream.rs`).
        case backupJobs
        var accountID: String? { if case .account(let id) = self { id } else { nil } }
        var topics: [String] { self == .backupJobs ? [NativeUpdateSource.backupJobTopic] : NativeUpdateSource.topics }
    }
    /// Account-scoped session lifecycle transition emitted on `account.session.changed`.
    public struct AccountSessionChangedEvent: Equatable, Sendable {
        public enum State: String, Equatable, Sendable {
            case unlocked
            case locked
            case removed
            case deleted
            case remoteDeleted = "remote_deleted"
            case unlinked
            /// True when the account has been permanently deleted or this device has been unlinked.
            public var requiresPostDeleteCleanup: Bool {
                self == .deleted || self == .remoteDeleted || self == .unlinked
            }
        }
        public enum Reason: String, Equatable, Sendable {
            case lock
            case signOut = "sign_out"
            case unlock
            case `switch`
            case created
            case restored
            case removed
            case appLock = "app_lock"
            case accountDeleted = "account_deleted"
            case selfUnlinked = "self_unlinked"
        }
        public let accountID: String
        public let state: State
        public let reason: Reason?
        public init(accountID: String, state: State, reason: Reason? = nil) {
            self.accountID = accountID
            self.state = state
            self.reason = reason
        }
        public static func parse(_ frame: JSONValue, fallbackAccount: String? = nil) -> AccountSessionChangedEvent? {
            let body = frame["body"]
            guard let rawState = body?["state"]?.string, let state = State(rawValue: rawState) else { return nil }
            let account = body?["local_account_id"]?.string
                ?? body?["account_id"]?.string
                ?? frame["account_id"]?.string
                ?? fallbackAccount
            guard let account, !account.isEmpty, account.utf8.count <= 256 else { return nil }
            let reason = body?["reason"]?.string.flatMap(Reason.init(rawValue:))
            return AccountSessionChangedEvent(accountID: account, state: state, reason: reason)
        }
    }
    /// `message.received` is what the SDK journal emits for an inbound row (`bus/journal/project.rs`); without it a new
    /// message reached an open chat only through `conversation.changed`. Every MLS group change is one `group.event`
    /// (posts, post states, membership, settings, read marks); the SDK delivers it on the account journal even unasked.
    static let topics = ["conversation.changed", sendChangedTopic, "surface.changed", "surface.resync", "surface.rejected", "surface.rpc.conflict", "call.changed", callMediaChangedTopic, "task.changed", "mcp.approval.request", "mcp.approval.granted", "mcp.approval.denied", "mcp.approval.resolved", "agent.approval", "message.received", "message.changed", "message.updated", groupEventTopic, "contact.changed", "contact.requested", "contact.accepted", "contact.declined", "contact.blocked", profileAvatarChangedTopic, "account.state", accountSessionChangedTopic, transientTopic, transferTopic, historyEraseTopic, identityChangedTopic, devicesChangedTopic, welcomeStateTopic]
    /// Account session transitions (`unlocked`, `locked`, `removed`, `deleted`, `remote_deleted`, `unlinked`).
    static let accountSessionChangedTopic = "account.session.changed"
    /// Async `conversation.send` delivery state transitions. Never logged.
    static let sendChangedTopic = "conversation.send.changed"
    /// Whole `M` row updates for an in-process voice call (`call.media.changed`). Routed to the media engine only; never logged.
    static let callMediaChangedTopic = "call.media.changed"
    /// Own profile avatar updates (`profile.avatar.changed`). Routed to avatar cache invalidators and invalidates read models.
    static let profileAvatarChangedTopic = "profile.avatar.changed"
    /// Live-only frames (typing indicators). They never invalidate read models.
    static let transientTopic = "message.transient"
    /// Upload and download progress snapshots (up to four a second per transfer). They go to the
    /// media engine only and never invalidate read models; their bodies carry message ids and are
    /// never logged.
    static let transferTopic = "attachment.transfer.changed"
    /// Progress of a PRX agent history erase (`{conversation_id, agent_id, attempt, state}`). It goes to the erase readers
    /// only; it changes no read model.
    static let historyEraseTopic = "prx.history.erase.changed"
    /// Direct-chat identity events whose payload the identity repository parses (see `EventFrame`).
    static let identityChangedTopic = "contact.identity_changed"
    static let devicesChangedTopic = "conversation.devices_changed"
    static let welcomeStateTopic = "conversation.welcome_state"
    /// MLS group events (M2); the payload goes to `NativeMlsGroupRepository.events` and is never logged.
    static let groupEventTopic = "group.event"
    static let payloadTopics: Set<String> = [identityChangedTopic, devicesChangedTopic, welcomeStateTopic, groupEventTopic]
    /// The only topic the SDK accepts on a subscription without an account.
    static let backupJobTopic = "account.backup.job.changed"
    static let closeQuietPeriod: Duration = .seconds(30)
    /// Capped exponential backoff schedule in milliseconds (250ms -> 500ms -> 1s -> 2s -> 4s -> 8s -> 15s -> 30s).
    public static let backoffScheduleMilliseconds: [Int] = [250, 500, 1_000, 2_000, 4_000, 8_000, 15_000, 30_000]
    /// Wait before reconnect `attempt` (1-based) after a resync or non-terminal close.
    public static func reconnectBackoff(attempt: Int) -> Duration {
        let index = min(max(attempt - 1, 0), backoffScheduleMilliseconds.count - 1)
        return .milliseconds(backoffScheduleMilliseconds[index])
    }
    /// Alias retained for callers and tests inspecting close backoff.
    static func closeBackoff(attempt: Int) -> Duration {
        reconnectBackoff(attempt: attempt)
    }
    private let client: RamfluxClient
    private let backoff: @Sendable (Int) -> Duration
    private var scope: Scope?
    private var observers: [UUID: AsyncStream<RepositoryUpdate>.Continuation] = [:]
    private var observerFilters: [UUID: ObservationFilter] = [:]
    private var transients: [UUID: AsyncStream<TransientFrame>.Continuation] = [:]
    private var eventSinks: [UUID: AsyncStream<EventFrame>.Continuation] = [:]
    /// Readers of transfer snapshots. They do not keep the subscription open and outlive scope changes.
    private var transfers: [UUID: AsyncStream<JSONValue>.Continuation] = [:]
    /// Readers of history erase progress. Like transfer readers they do not keep the subscription open.
    private var erasures: [UUID: AsyncStream<JSONValue>.Continuation] = [:]
    /// Readers of `call.media.changed` `M` rows. Never logged; do not keep the subscription open.
    private var callMediaReaders: [UUID: AsyncStream<JSONValue>.Continuation] = [:]
    /// Readers of `profile.avatar.changed` events. Never logged; do not keep the subscription open.
    private var avatarReaders: [UUID: AsyncStream<JSONValue>.Continuation] = [:]
    /// Readers of `conversation.send.changed` events. Never logged; do not keep the subscription open.
    private var sendChangedReaders: [UUID: AsyncStream<(account: String?, event: SendChangedEvent)>.Continuation] = [:]
    private var subscription: EventSubscription?
    private var pump: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectGeneration: UInt64 = 0
    private var epoch: UInt64 = 0
    private var resyncs = 0
    private var closes = 0
    private var openedAt: ContinuousClock.Instant?
    private var tail: Task<Void, Never>?
    /// The SDK is suspended for the background: observers stay registered and the subscription reopens
    /// on resume, which invalidates every observer once so each screen re-reads what changed meanwhile.
    private var suspended = false
    /// Leases that keep the subscription closed (see `unattended`); nothing opens while this is above zero.
    private var detached = 0
    /// A subscription the core closed for good, and the account its lock names (nil when the core named none and the
    /// scope has no account). Its scope does not open again until that account is unlocked.
    struct Termination: Equatable, Sendable { let scope: Scope; let account: String? }
    private var terminated: Termination?
    /// Readers of terminal closes; each receives the id of the account to show locked.
    private var terminationReaders: [UUID: AsyncStream<String>.Continuation] = [:]
    /// Readers of `account.session.changed` events (deleted, remote_deleted, unlinked, locked, etc.).
    private var sessionChangedReaders: [UUID: AsyncStream<AccountSessionChangedEvent>.Continuation] = [:]
    public init(client: RamfluxClient, backoff: @escaping @Sendable (Int) -> Duration = NativeUpdateSource.reconnectBackoff(attempt:)) {
        self.client = client
        self.backoff = backoff
    }
    /// Closes the native subscription before the SDK suspends; observers are kept.
    public func suspendForBackground() async {
        await serialized { hub in await hub.pause() }
    }
    /// Reopens the subscription after the SDK resumed and resets reconnect backoff.
    public func resumeAfterBackground() async {
        await serialized { hub in await hub.unpause() }
    }
    /// Resets reconnect backoff and opens the subscription immediately if it was waiting in backoff.
    public func networkRecovered() async {
        await serialized { hub in await hub.resetBackoffAndReconnect() }
    }
    private func cancelReconnect() {
        reconnectGeneration &+= 1
        reconnectTask?.cancel()
        reconnectTask = nil
    }
    private func pause() async {
        suspended = true
        resyncs = 0; closes = 0
        cancelReconnect()
        await close(finishing: false)
    }
    private func unpause() async {
        resyncs = 0; closes = 0
        cancelReconnect()
        if suspended { suspended = false }
        if subscription == nil, detached == 0 { await open() }
    }
    private func resetBackoffAndReconnect() async {
        resyncs = 0; closes = 0
        cancelReconnect()
        if !suspended, detached == 0, subscription == nil, scope != nil, !observers.isEmpty, terminated?.scope != scope {
            await open()
        }
    }
    /// Runs `body` while this client's subscription is not attended for an account other than `account`
    /// (nil: for any account). Core refuses app-lock calls for another account on an attended connection, so the
    /// subscription is closed (its `subscription.close` answer awaited) before `body` and reopened for the same
    /// scope afterwards, which tells every observer to reload. Nested leases share one close and one reopen.
    public func unattended<T: Sendable>(for account: String?, _ body: @Sendable () async throws -> T) async throws -> T {
        let held = LeaseMark()
        await serialized { hub in await hub.detach(for: account, held: held) }
        do {
            let value = try await body()
            await reattach(held: held)
            return value
        } catch {
            await reattach(held: held)
            throw error
        }
    }
    private func detach(for account: String?, held: LeaseMark) async {
        let attendedElsewhere = subscription != nil && scope?.accountID != nil && (account == nil || scope?.accountID != account)
        guard attendedElsewhere || detached > 0 || subscription == nil else { return }
        detached += 1; held.flag.withLock { $0 = true }
        if subscription != nil { await close(finishing: false) }
    }
    private func reattach(held: LeaseMark) async {
        await serialized { hub in
            guard held.flag.withLock({ value in let was = value; value = false; return was }) else { return }
            await hub.release()
        }
    }
    private func release() async {
        guard detached > 0 else { return }
        detached -= 1
        if detached == 0, !suspended, scope != nil, !observers.isEmpty, subscription == nil { await open() }
    }
    /// The bodies of `attachment.transfer.changed` frames of whichever account is observed, while a
    /// subscription is open. Reading does not open one; the stream ends when the caller stops.
    public func transferEvents() -> AsyncStream<JSONValue> {
        let id = UUID()
        let pair = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .bufferingNewest(64))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.dropTransfer(id) } }
        transfers[id] = pair.continuation
        return pair.stream
    }
    private func dropTransfer(_ id: UUID) { transfers[id] = nil }
    /// The bodies of `prx.history.erase.changed` events of the subscribed account while the stream is read.
    public func historyEraseEvents() -> AsyncStream<JSONValue> {
        let id = UUID()
        let pair = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .bufferingNewest(32))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.dropErasure(id) } }
        erasures[id] = pair.continuation
        return pair.stream
    }
    private func dropErasure(_ id: UUID) { erasures[id] = nil }
    /// The bodies of `call.media.changed` events while the stream is read. Never logged.
    public func callMediaEvents() -> AsyncStream<JSONValue> {
        let id = UUID()
        let pair = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .bufferingNewest(32))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.dropCallMediaReader(id) } }
        callMediaReaders[id] = pair.continuation
        return pair.stream
    }
    private func dropCallMediaReader(_ id: UUID) { callMediaReaders[id] = nil }
    /// The bodies of `profile.avatar.changed` events while the stream is read. Never logged.
    public func avatarEvents() -> AsyncStream<JSONValue> {
        let id = UUID()
        let pair = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .bufferingNewest(16))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.dropAvatarReader(id) } }
        avatarReaders[id] = pair.continuation
        return pair.stream
    }
    private func dropAvatarReader(_ id: UUID) { avatarReaders[id] = nil }
    /// Typed `conversation.send.changed` events of whichever account is observed, while a
    /// subscription is open. Reading does not open one; the stream ends when the caller stops.
    public func sendChangedEvents() -> AsyncStream<SendChangedEvent> {
        let updates = sendChangedUpdates()
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            let task = Task {
                for await update in updates { continuation.yield(update.event) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    /// Account-scoped `conversation.send.changed` events for the repository outbox and media engine.
    func sendChangedUpdates() -> AsyncStream<(account: String?, event: SendChangedEvent)> {
        let id = UUID()
        let pair = AsyncStream<(account: String?, event: SendChangedEvent)>.makeStream(bufferingPolicy: .bufferingNewest(64))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.dropSendChangedReader(id) } }
        sendChangedReaders[id] = pair.continuation
        return pair.stream
    }
    private func dropSendChangedReader(_ id: UUID) { sendChangedReaders[id] = nil }
    /// Number of live observers; for tests and diagnostics.
    public var observerCount: Int { observers.count }
    /// Whether the core closed the current or last scope's subscription for good; for tests and diagnostics.
    public var isTerminated: Bool { terminated != nil }
    /// The account ids whose lock (or failed permission check) made the core close the subscription for good, in order.
    /// Reading does not open a subscription; the stream ends when the caller stops reading.
    public func terminations() -> AsyncStream<String> {
        let id = UUID()
        let pair = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(8))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.dropTerminationReader(id) } }
        terminationReaders[id] = pair.continuation
        return pair.stream
    }
    private func dropTerminationReader(_ id: UUID) { terminationReaders[id] = nil }
    /// Stream of typed `account.session.changed` events (`deleted`, `remote_deleted`, `unlinked`, etc.).
    /// Reading does not open a subscription; the stream ends when the caller stops reading.
    public func sessionChangedEvents() -> AsyncStream<AccountSessionChangedEvent> {
        let id = UUID()
        let pair = AsyncStream<AccountSessionChangedEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.dropSessionChangedReader(id) } }
        sessionChangedReaders[id] = pair.continuation
        return pair.stream
    }
    private func dropSessionChangedReader(_ id: UUID) { sessionChangedReaders[id] = nil }
    /// `account` was unlocked: a subscription the core closed for good because of that account is opened afresh (new
    /// subscription, nothing carried over from the closed one), which tells every observer to reload. Any other
    /// unlock leaves a terminated scope closed. Nothing happens when no termination is held.
    public func unlocked(account: String) async {
        await serialized { hub in await hub.reopenAfterUnlock(account) }
    }
    private func reopenAfterUnlock(_ account: String) async {
        guard let held = terminated, held.account == nil || held.account == account else { return }
        terminated = nil
        resyncs = 0; closes = 0
        cancelReconnect()
        EventDiagnostics.note("subscription termination cleared by unlock")
        if subscription == nil, detached == 0, !suspended, scope != nil, !observers.isEmpty { await open() }
    }
    /// Registers an observer with an optional topic-scoped filter (defaults to `.all`).
    /// With `transientFrames`, the observation also carries the live `message.transient` frames of the account.
    public func observe(account: String, filter: ObservationFilter = .all, transientFrames: Bool = false, eventFrames: Bool = false) async -> RepositoryObservation {
        await observe(scope: .account(account), filter: filter, transientFrames: transientFrames, eventFrames: eventFrames)
    }
    /// Registers an observer of backup and restore job changes while no account is open (restoring onto a
    /// new install). It ends any account observers, like observing another account does.
    public func observeBackupJobs() async -> RepositoryObservation {
        await observe(scope: .backupJobs, filter: ObservationFilter(domains: [.backup]), transientFrames: false, eventFrames: false)
    }
    private func observe(scope: Scope, filter: ObservationFilter, transientFrames: Bool, eventFrames: Bool) async -> RepositoryObservation {
        let id = UUID()
        let pair = AsyncStream<RepositoryUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        let frames = transientFrames ? AsyncStream<TransientFrame>.makeStream(bufferingPolicy: .bufferingNewest(32)) : nil
        let payloads = eventFrames ? AsyncStream<EventFrame>.makeStream(bufferingPolicy: .bufferingNewest(32)) : nil
        await serialized { hub in await hub.join(id: id, scope: scope, filter: filter, continuation: pair.continuation, transient: frames?.continuation, events: payloads?.continuation) }
        return RepositoryObservation(stream: pair.stream, transient: frames?.stream, events: payloads?.stream, onStop: { [weak self] in await self?.remove(id) })
    }
    private func remove(_ id: UUID) async {
        await serialized { hub in await hub.leave(id: id) }
    }
    /// Membership and native lifecycle changes run one at a time; the pump never awaits this chain.
    private func serialized(_ work: @escaping @Sendable (NativeUpdateSource) async -> Void) async {
        let previous = tail
        let next = Task { await previous?.value; await work(self) }
        tail = next; await next.value
    }
    private func join(id: UUID, scope: Scope, filter: ObservationFilter, continuation: AsyncStream<RepositoryUpdate>.Continuation, transient: AsyncStream<TransientFrame>.Continuation?, events: AsyncStream<EventFrame>.Continuation?) async {
        if self.scope != scope { cancelReconnect(); await close(finishing: true); self.scope = scope }
        observers[id] = continuation; observerFilters[id] = filter; transients[id] = transient; eventSinks[id] = events
        if subscription == nil {
            if reconnectTask == nil { await open() }
        } else if filter.matches(.resyncAll) {
            continuation.yield(.invalidated)
        }
    }
    private func leave(id: UUID) async {
        guard let continuation = observers.removeValue(forKey: id) else { return }
        observerFilters[id] = nil
        continuation.finish(); transients.removeValue(forKey: id)?.finish(); eventSinks.removeValue(forKey: id)?.finish()
        if observers.isEmpty { cancelReconnect(); await close(finishing: false); scope = nil }
    }
    private func open() async {
        guard !suspended, detached == 0, let scope, !observers.isEmpty, terminated?.scope != scope else { return }
        cancelReconnect()
        do {
            try await client.resetEvents()
            let filter = try SubscriptionFilter(accountID: scope.accountID, topics: scope.topics, attendedFrontend: true)
            let opened = try await client.events(filter)
            epoch &+= 1; let current = epoch
            subscription = opened; openedAt = .now
            EventDiagnostics.note("subscription open epoch=\(current) observers=\(observers.count)")
            pump = Task { [weak self] in
                do {
                    for try await frame in opened.stream { await self?.delivered(frame, epoch: current) }
                    await self?.ended(epoch: current, failure: nil)
                } catch { await self?.ended(epoch: current, failure: error) }
            }
            broadcastSignal(.resyncAll)
        } catch {
            if Self.ending(error) != .failed {
                closes += 1
                scheduleReconnect(wait: backoff(closes))
            } else {
                fail(AppFailure.map(error))
            }
        }
    }
    private func close(finishing: Bool) async {
        epoch &+= 1
        let stopping = subscription, joining = pump
        subscription = nil; pump = nil
        stopping?.cancel(); await stopping?.stop(); await joining?.value
        if finishing {
            for continuation in observers.values { continuation.finish() }
            observers.removeAll(); observerFilters.removeAll(); finishTransients(); resyncs = 0; closes = 0
        }
    }
    /// Classifies an incoming event frame into a topic-scoped signal so unrelated observers are not woken.
    public static func classify(_ frame: JSONValue) -> UpdateSignal {
        let topic = frame["method"]?.string ?? frame["topic"]?.string ?? ""
        let conversationID = extractConversationID(frame)
        switch topic {
        case "message.received", "message.changed", "message.updated", sendChangedTopic:
            return .messages(conversationID: conversationID)
        case "conversation.changed", devicesChangedTopic, welcomeStateTopic:
            return .conversations(conversationID: conversationID)
        case "call.changed", callMediaChangedTopic:
            return .calls
        case "contact.changed", "contact.requested", "contact.accepted", "contact.declined", "contact.blocked", identityChangedTopic:
            return .contacts
        case groupEventTopic:
            return .mlsGroups
        case profileAvatarChangedTopic:
            return .avatars
        case "surface.changed", "surface.resync", "surface.rejected", "surface.rpc.conflict":
            return .cards
        case "task.changed", "mcp.approval.request", "mcp.approval.granted", "mcp.approval.denied", "mcp.approval.resolved", "agent.approval":
            return .tasks
        case backupJobTopic:
            return .backup
        case "account.state":
            return .account
        case "account.session.changed", "account.app_lock.changed", "stream.lagged":
            return .resyncAll
        default:
            return .resyncAll
        }
    }
    private static func extractConversationID(_ frame: JSONValue) -> String? {
        if let id = frame["body"]?["conversation_id"]?.string, !id.isEmpty { return id }
        if let id = frame["body"]?["message"]?["conversation_id"]?.string, !id.isEmpty { return id }
        if let id = frame["conversation_id"]?.string, !id.isEmpty { return id }
        return nil
    }
    private func delivered(_ frame: JSONValue, epoch current: UInt64) {
        guard current == epoch else { return }
        resyncs = 0; closes = 0
        let topic = frame["method"]?.string ?? frame["topic"]?.string
        EventDiagnostics.note("frame topic=\(topic ?? "?") epoch=\(current) observers=\(observers.count)")
        if topic == Self.transferTopic {
            if let body = frame["body"], case .object = body { for continuation in transfers.values { continuation.yield(body) } }
            return
        }
        if topic == Self.historyEraseTopic {
            if let body = frame["body"], case .object = body { for continuation in erasures.values { continuation.yield(body) } }
            return
        }
        if topic == Self.callMediaChangedTopic {
            if let body = frame["body"], case .object = body { for continuation in callMediaReaders.values { continuation.yield(body) } }
            return
        }
        if topic == Self.sendChangedTopic {
            if let body = frame["body"], case .object = body, let event = SendChangedEvent.parse(body) {
                let account = frame["account_id"]?.string ?? scope?.accountID
                for continuation in sendChangedReaders.values { continuation.yield((account, event)) }
                if event.deliveryState == .submitted {
                    broadcastSignal(.messages(conversationID: event.conversationID))
                }
            }
            return
        }
        if topic == Self.profileAvatarChangedTopic {
            if let body = frame["body"], case .object = body { for continuation in avatarReaders.values { continuation.yield(body) } }
            broadcastSignal(.avatars); return
        }
        if topic == Self.accountSessionChangedTopic {
            if let event = AccountSessionChangedEvent.parse(frame, fallbackAccount: scope?.accountID) {
                for continuation in sessionChangedReaders.values { continuation.yield(event) }
            }
            broadcastSignal(.resyncAll); return
        }
        if let topic, Self.payloadTopics.contains(topic) {
            if !eventSinks.isEmpty, let body = frame["body"], let bytes = try? JSONEncoder().encode(body), bytes.count <= 65_536 {
                let value = EventFrame(topic: topic, body: bytes)
                for continuation in eventSinks.values { continuation.yield(value) }
            }
            broadcastSignal(Self.classify(frame)); return
        }
        guard topic == Self.transientTopic else { broadcastSignal(Self.classify(frame)); return }
        guard !transients.isEmpty, let body = frame["body"], let bytes = try? JSONEncoder().encode(body), bytes.count <= 65_536 else { return }
        let value = TransientFrame(topic: Self.transientTopic, body: bytes)
        for continuation in transients.values { continuation.yield(value) }
    }
    private func ended(epoch current: UInt64, failure: (any Error)?) {
        guard current == epoch else { return }
        Task { await serialized { hub in await hub.recover(epoch: current, failure: failure) } }
    }
    private func recover(epoch current: UInt64, failure: (any Error)?) async {
        guard current == epoch else { return }
        EventDiagnostics.note("subscription ended epoch=\(current) failure=\(failure.map { String(describing: type(of: $0)) } ?? "none")")
        if let ended = failure as? SubscriptionTerminated, let scope {
            // Terminal: no automatic resubscription. Observers stay registered and reload once the unlock reopens it.
            cancelReconnect()
            await close(finishing: false)
            resyncs = 0; closes = 0
            terminated = Termination(scope: scope, account: ended.account ?? scope.accountID)
            if let account = ended.account ?? scope.accountID { for reader in terminationReaders.values { reader.yield(account) } }
            return
        }
        // A subscription that stayed open for a while before ending resets the backoff streak.
        if let openedAt, ContinuousClock.now - openedAt >= Self.closeQuietPeriod { resyncs = 0; closes = 0 }
        let wait: Duration
        switch Self.ending(failure) {
        case .resync:
            resyncs += 1
            wait = backoff(resyncs)
            EventDiagnostics.note("subscription resync required; reopening attempt=\(resyncs)")
        case .closed:
            closes += 1
            wait = backoff(closes)
            EventDiagnostics.note("subscription closed by the SDK; reopening from the head attempt=\(closes)")
        case .failed:
            cancelReconnect()
            await close(finishing: false)
            if let failure { fail(AppFailure.map(failure)) } else { finishAll() }
            return
        }
        await close(finishing: false)
        guard !suspended, detached == 0, scope != nil, !observers.isEmpty else { return }
        scheduleReconnect(wait: wait)
    }
    private func scheduleReconnect(wait: Duration) {
        reconnectGeneration &+= 1
        let generation = reconnectGeneration
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard !Task.isCancelled, let self else { return }
            await self.serialized { hub in await hub.finishReconnect(generation: generation) }
        }
    }
    private func finishReconnect(generation: UInt64) async {
        guard reconnectGeneration == generation else { return }
        reconnectTask = nil
        guard subscription == nil, !suspended, detached == 0 else { return }
        await open()
    }
    /// How a subscription ended that nobody asked to stop.
    enum Ending: Equatable { case resync, closed, failed }
    /// Resync (overflow, lag, credit exhaustion, and a lag notice with reason `backlog_overflow`) and a close by the SDK
    /// (`closed`, or an end without an error) both reopen from the head with capped exponential backoff; anything else is a failure.
    static func ending(_ failure: (any Error)?) -> Ending {
        guard let failure else { return .closed }
        if (failure as? BridgeError) == .resyncRequired || (failure as? CoreFailure)?.code == .resyncRequired { return .resync }
        if (failure as? BridgeError) == .closed || (failure as? CoreFailure)?.code == .closed { return .closed }
        if let code = (failure as? CoreFailure)?.code,
           code == .suspended || code == .accountBusy || code == .rateLimited || code == .transportUnavailable {
            return .closed
        }
        return .failed
    }
    private func broadcastSignal(_ signal: UpdateSignal) {
        for (id, continuation) in observers {
            let filter = observerFilters[id] ?? .all
            if filter.matches(signal) {
                continuation.yield(.invalidated)
            }
        }
    }
    private func broadcast(_ update: RepositoryUpdate) { for continuation in observers.values { continuation.yield(update) } }
    private func fail(_ failure: AppFailure) { broadcast(.failed(failure)); finishAll() }
    private func finishAll() {
        cancelReconnect()
        for continuation in observers.values { continuation.finish() }
        observers.removeAll(); observerFilters.removeAll(); finishTransients(); scope = nil; resyncs = 0; closes = 0
    }
    private func finishTransients() {
        for continuation in transients.values { continuation.finish() }; transients.removeAll()
        for continuation in eventSinks.values { continuation.finish() }; eventSinks.removeAll()
    }
    deinit { reconnectTask?.cancel(); subscription?.cancel(); pump?.cancel() }
}
