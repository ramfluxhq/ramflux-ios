// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Observation
import Synchronization
import AppData
import RamfluxCore
@Observable @MainActor public final class SettingsViewModel {
    public private(set) var state: SettingsState
    private let account: String?
    private let repository: any SettingsRepository
    private let nodes: any NodeRepository
    private let preferences: any PreferencesRepository
    private let avatars: any AvatarRepository
    private let credentials: any SystemCredentialStoring
    private let beforeDestructiveAccountAction: @MainActor () async -> Void
    private let emit: (SettingsEvent) -> Void
    @ObservationIgnored private var read: Task<Void, Never>?
    @ObservationIgnored private var avatarTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAvatarImage: Data?
    @ObservationIgnored private var pendingAvatarRemove = false
    @ObservationIgnored private var sideTask: Task<Void, Never>?
    @ObservationIgnored private var diagnosticExportTask: Task<Void, Never>?
    @ObservationIgnored private var mutation: Task<Void, Never>?
    @ObservationIgnored private var observer: Task<Void, Never>?
    @ObservationIgnored private var epoch: UInt64 = 0
    @ObservationIgnored private var readID: UInt64 = 0
    @ObservationIgnored private var watchID: UInt64 = 0
    @ObservationIgnored private var pendingRefresh = false
    /// The Username page's tasks. Bumped when the account is locked, signed out, removed or the page disappears,
    /// so a late reply for another or a locked account is dropped.
    @ObservationIgnored private var usernameEpoch: UInt64 = 0
    @ObservationIgnored private var claimTask: Task<Void, Never>?
    @ObservationIgnored private var usernameRead: Task<Void, Never>?
    /// Tags each status read; a read whose ticket is no longer current (a claim started or finished meanwhile) is dropped.
    @ObservationIgnored private var usernameTicket: UInt64 = 0
    @ObservationIgnored private var lastUsernameRead: ContinuousClock.Instant?
    /// The account-code request core opened for a weakening change; resumed once with the code, or nil.
    @ObservationIgnored private var codeAnswer: CheckedContinuation<SecretBytes?, Never>?
    @ObservationIgnored private var codeTimer: Task<Void, Never>?
    /// The user closed the code sheet (or the screen left): a refusal that follows is not shown as an error.
    @ObservationIgnored private var userDismissedCode = false
    /// Manual 6-digit code continuation opened during primary `account.delete` when Route A biometric
    /// unseal is unavailable, declined, or failed.
    @ObservationIgnored private var deleteCodeAnswer: CheckedContinuation<SecretBytes?, Never>?
    @ObservationIgnored private var deleteCodeTimer: Task<Void, Never>?
    @ObservationIgnored private var userDismissedDeleteCode = false
    public init(repository: any SettingsRepository, nodes: any NodeRepository, preferences: any PreferencesRepository,
                avatars: any AvatarRepository = UnavailableAvatarRepository(),
                credentials: any SystemCredentialStoring = UnavailableSystemCredentialStore(),
                beforeDestructiveAccountAction: @escaping @MainActor () async -> Void = {},
                account: String?, state: SettingsState = SettingsState(), emit: @escaping (SettingsEvent) -> Void) {
        self.repository = repository; self.nodes = nodes; self.preferences = preferences; self.avatars = avatars; self.credentials = credentials; self.beforeDestructiveAccountAction = beforeDestructiveAccountAction; self.account = account; self.state = state; self.emit = emit
        self.state.accountOpen = account != nil
    }
    /// Syncs the account record (e.g. display name) when the shell's account list refreshes after the page opened.
    public func updateAccount(_ record: AccountRecord?) {
        guard let record, record.id == account else { return }
        if state.account != record { state.account = record }
    }
    public func send(_ action: SettingsAction) {
        switch action {
        case .appeared, .refresh:
            refresh(); observe()
            // A configure in flight answers with its own record; a read started now could land after it with the old one.
            if state.route == .appLock, !state.busy { readAppLock() }
            if state.route == .privacy, !state.accountReachBusy { readAccountReach() }
            if state.route == .privacy, !state.callAlwaysRelayBusy { readCallAlwaysRelay() }
            if state.route == .username { readUsername() }
            if (state.route == .account || state.route == .settings) && !state.avatarBusy { readOwnAvatar() }
        case .configureAppLock(let enabled, let timeout):
            guard let account, !state.busy, state.appLock?.state != .unavailable else { return }
            // While the code is throttled or used up, a weakening change cannot succeed: nothing is sent.
            if weakensAppLock(enabled: enabled, timeout: timeout), appLockCodeBlocked { return }
            state.busy = true; state.failure = nil; state.appLockTurningOff = !enabled; let current = epoch; userDismissedCode = false
            mutation = Task { [weak self, repository] in
                // Core asks for the account code only for a weakening change; the answer comes from the sheet below.
                let result = await repository.configureAppLock(account: account, enabled: enabled, timeoutMilliseconds: timeout,
                    credentials: { [weak self] action in await self?.answerAccountCode(action) }, operationID: UUID().uuidString)
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                self.state.busy = false
                switch result {
                case .success(let record): self.apply(record); self.emit(.appLockChanged(record.enabled))
                case .failure(let failure):
                    // A dismissed sheet is a refusal the user chose: the stored state is shown again, with no error text.
                    self.state.failure = failure == .accountCode(.reauthRequired) && self.userDismissedCode ? nil : failure
                    self.readAppLock()
                }
            }
        case .submitAccountCode(let input):
            guard state.codePrompt, codeAnswer != nil else { input.erase(); return }
            if let issue = input.accountCodeIssue { input.erase(); state.failure = .accountCode(issue); return }
            guard let code = input.takeAccountCode() else { input.erase(); return }
            finishAccountCode(code)
        case .cancelAccountCode:
            userDismissedCode = true; finishAccountCode(nil)
        case .open(.pairDevice):
            guard state.snapshot.accountID != nil else {
                state.failure = repository.unavailable(.pairing)
                return
            }
            guard state.localIsPrimary else {
                state.failure = .pairing(.primaryRequired)
                return
            }
            emit(.navigate(.pairDevice))
        case .open(let route): emit(.navigate(route))
        case .appearance(let mode):
            guard !state.busy else { return }
            mutate { [preferences] in
                switch await preferences.setAppearance(mode) { case .success: .appearance(mode); case .failure(let failure): .failure(failure) }
            }
        case .retention(let seconds): state.retentionSeconds = seconds
        case .saveRetention:
            guard account != nil else { return }; let seconds = state.retentionSeconds
            dispatch(PendingSettingsMutation(change: .retention(seconds), operationID: UUID().uuidString))
        case .requestPolicy(let autoAccept):
            guard account != nil else { return }
            dispatch(PendingSettingsMutation(change: .requestPolicy(autoAccept: autoAccept), operationID: UUID().uuidString))
        case .setAccountReach(let open):
            guard let account, let current = state.accountReach, !state.accountReachBusy else { return }
            let target: AccountReachMode = open ? .open : .contactsOnly
            guard current.mode != target else { return }
            state.accountReachBusy = true; state.accountReachFailure = nil
            let currentEpoch = epoch
            Task { [weak self, repository] in
                let result = await repository.setAccountReach(account: account, mode: target, expectedRevision: current.revision, operationID: UUID().uuidString)
                guard !Task.isCancelled, let self, self.epoch == currentEpoch else { return }
                self.state.accountReachBusy = false
                switch result {
                case .success(let updated): self.state.accountReach = updated; self.state.accountReachFailure = nil
                case .failure(let failure):
                    self.state.accountReachFailure = failure
                    self.readAccountReach(clearFailure: false)
                }
            }
        case .setCallAlwaysRelay(let alwaysRelay):
            guard let account, let current = state.callAlwaysRelay, !state.callAlwaysRelayBusy else { return }
            guard current != alwaysRelay else { return }
            state.callAlwaysRelayBusy = true; state.callAlwaysRelayFailure = nil
            let currentEpoch = epoch
            Task { [weak self, repository] in
                let result = await repository.setCallAlwaysRelay(account: account, alwaysRelay: alwaysRelay, operationID: UUID().uuidString)
                guard !Task.isCancelled, let self, self.epoch == currentEpoch else { return }
                self.state.callAlwaysRelayBusy = false
                switch result {
                case .success(let updated): self.state.callAlwaysRelay = updated; self.state.callAlwaysRelayFailure = nil
                case .failure(let failure):
                    self.state.callAlwaysRelayFailure = failure
                    self.readCallAlwaysRelay(clearFailure: false)
                }
            }
        case .exportDiagnostics:
            guard !state.exportingDiagnostics else { return }
            state.exportingDiagnostics = true
            state.failure = nil
            let currentEpoch = epoch
            let targetAccount = account ?? state.snapshot.accountID
            diagnosticExportTask?.cancel()
            diagnosticExportTask = Task { [weak self, repository] in
                let result = await repository.exportSanitizedDiagnostics(account: targetAccount)
                guard !Task.isCancelled, let self, self.epoch == currentEpoch else { return }
                self.diagnosticExportTask = nil
                self.state.exportingDiagnostics = false
                switch result {
                case .success(let url):
                    self.state.diagnosticExportURL = url
                case .failure(let failure):
                    self.state.diagnosticExportURL = nil
                    self.state.failure = failure
                }
            }
        case .dismissDiagnosticExport:
            state.diagnosticExportURL = nil
        case .startChangeCode: guard account != nil, !state.busy else { return }; state.failure = nil; state.codeChanged = false; state.changingCode = true
        case .cancelChangeCode: if !state.busy { state.changingCode = false }
        case .submitChangeCode(let input):
            guard let account, state.changingCode, !state.busy else { input.erase(); return }
            if let issue = input.accountCodeIssue { input.erase(); state.failure = .accountCode(issue); return }
            state.busy = true; state.failure = nil; let current = epoch
            mutation = Task { [weak self, repository] in
                let result = await repository.changeCode(account: account, credentials: input, operationID: UUID().uuidString)
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                self.state.busy = false
                switch result {
                case .success: self.state.changingCode = false; self.state.codeChanged = true
                case .failure(let failure): self.state.failure = failure
                }
            }
        case .openSystemLanguage: emit(.openSystemSettings)
        case .recoverNetworking: if state.snapshot.needsNetworkingRecovery, state.snapshot.accountID != nil, !state.busy { state.failure = nil; state.confirmingNetworkingRecovery = true }
        case .confirmRecoverNetworking:
            guard state.confirmingNetworkingRecovery else { return }
            state.confirmingNetworkingRecovery = false
            if state.snapshot.needsNetworkingRecovery, let account = state.snapshot.accountID { emit(.recoverNetworking(account)) }
        case .requestRevoke(let id):
            guard !state.busy, !state.unknownMutation,
                  let device = state.snapshot.devices.first(where: { $0.id == id }),
                  state.canRevoke(device) else { return }
            state.failure = nil
            state.pendingRevoke = device
        case .confirmRevoke(let id):
            guard account != nil,
                  let device = state.pendingRevoke,
                  device.id == id,
                  let current = state.snapshot.devices.first(where: { $0.id == id }),
                  state.canRevoke(current) else {
                if state.pendingRevoke?.id == id { state.pendingRevoke = nil }
                return
            }
            dispatch(PendingSettingsMutation(change: .revoke(current), operationID: UUID().uuidString))
        case .cancelRevoke: if !state.busy { state.pendingRevoke = nil }
        case .lock:
            // "Lock now" exists only while the app lock is on and usable; the core refuses it otherwise (`app_lock_disabled`).
            guard account != nil, let record = state.appLock, record.enabled, record.state != .unavailable else { return }
            clearUsername()
            dispatch(PendingSettingsMutation(change: .lock, operationID: UUID().uuidString))
        case .requestSignOut: if account != nil, !state.busy, !state.unknownMutation { state.failure = nil; state.confirmingSignOut = true }
        case .signOut:
            // Only the confirmation's Sign out button sends this; the row itself sends `requestSignOut`.
            guard account != nil, state.confirmingSignOut else { return }
            clearUsername()
            dispatch(PendingSettingsMutation(change: .signOut, operationID: UUID().uuidString))
        case .requestRemoveLocal: if account != nil, !state.busy, !state.unknownMutation { state.failure = nil; state.confirmingRemoval = true; state.removalAcknowledged = false }
        case .acknowledgeRemoveLocal(let value): if state.confirmingRemoval, !state.busy { state.removalAcknowledged = value }
        case .confirmRemoveLocal:
            guard account != nil, state.confirmingRemoval, state.removalAcknowledged else { return }
            clearUsername()
            dispatch(PendingSettingsMutation(change: .removeLocal, operationID: UUID().uuidString))
        case .requestDeleteAccount:
            guard account != nil, !state.busy, !state.unknownMutation, state.snapshot.canDeleteAccount else { return }
            state.failure = nil
            let initialFlow: DeleteAccountModalState.AuthFlow = state.snapshot.accountDeleteMode == .primaryReauth ? .primaryReauth : .recoveryPhrase
            state.deleteAccount = DeleteAccountModalState(flow: initialFlow)
        case .switchDeleteAuthFlow(let flow):
            guard var modal = state.deleteAccount, !state.busy || modal.askingAccountCode else { return }
            if modal.askingAccountCode {
                userDismissedDeleteCode = true
                finishDeleteAccountCode(nil)
            }
            modal.flow = flow
            modal.askingAccountCode = false
            modal.operationID = UUID().uuidString
            state.deleteAccount = modal
            state.failure = nil
        case .confirmDeleteAccountPrimary(let biometricPrompt):
            guard let account, let modal = state.deleteAccount, modal.flow == .primaryReauth, !state.busy else { return }
            clearUsername()
            let deletedName = (state.account ?? AccountRecord(id: account, displayName: state.snapshot.displayName ?? "", isLocked: false)).title()
            let opID = modal.operationID
            state.busy = true; state.failure = nil; userDismissedDeleteCode = false
            let current = epoch
            mutation = Task { [weak self, repository, credentials, beforeDestructiveAccountAction] in
                // Hang up / block any active CallKit call BEFORE calling SDK; NEVER purge push routes, media, or biometrics before Ok!
                await beforeDestructiveAccountAction()
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                let result = await repository.deleteAccount(
                    account: account,
                    authMode: .reauth,
                    credentials: { [weak self] action in
                        guard action == .unlock else { return nil }
                        // Route A: try hardware biometric unseal first; fall back to manual 6-digit keypad.
                        if credentials.hasBiometricUnlock(accountID: account) {
                            let bio = await credentials.loadBiometricUnlockCode(accountID: account, prompt: biometricPrompt)
                            switch bio {
                            case .success(let code):
                                return code
                            case .failure(let error):
                                if error == .authenticationFailed || error == .notFound {
                                    await MainActor.run { [weak self] in
                                        self?.state.deleteAccount?.recommendRecoveryPhraseFallback = true
                                    }
                                }
                            }
                        }
                        return await self?.answerDeleteAccountCode()
                    },
                    operationID: opID
                )
                guard !Task.isCancelled, self.epoch == current else { return }
                self.state.busy = false
                self.state.deleteAccount?.askingAccountCode = false
                switch result {
                case .success:
                    self.state.deleteAccount = nil
                    self.emit(.deleted(deletedName))
                case .failure(let failure):
                    if failure == .pairing(.credentialInputRefused), self.userDismissedDeleteCode {
                        self.state.failure = nil
                    } else {
                        self.state.failure = failure
                    }
                    if failure == .accountCode(.attemptsExhausted)
                        || failure == .accountCode(.deviceUnlockUnavailable)
                        || failure == .typedRefusal("stale_authority_epoch") {
                        self.state.deleteAccount?.recommendRecoveryPhraseFallback = true
                    } else if failure == .typedRefusal("primary_mobile_or_recovery_phrase_required") {
                        self.state.deleteAccount?.flow = .recoveryPhrase
                        self.state.deleteAccount?.recommendRecoveryPhraseFallback = true
                    }
                    self.state.deleteAccount?.operationID = UUID().uuidString
                }
            }
        case .submitDeleteAccountCode(let input):
            guard state.deleteAccount?.askingAccountCode == true, deleteCodeAnswer != nil else { input.erase(); return }
            if let issue = input.accountCodeIssue { input.erase(); state.failure = .accountCode(issue); return }
            guard let code = input.takeAccountCode() else { input.erase(); return }
            state.failure = nil
            finishDeleteAccountCode(code)
        case .submitDeleteAccountPhrase(let input):
            guard let account, let modal = state.deleteAccount, modal.flow == .recoveryPhrase, !state.busy else { input.erase(); return }
            guard let phrase = input.takeRecoveryPhrase() else {
                input.erase()
                state.failure = .typedRefusal("invalid_recovery_phrase")
                return
            }
            clearUsername()
            let deletedName = (state.account ?? AccountRecord(id: account, displayName: state.snapshot.displayName ?? "", isLocked: false)).title()
            let opID = modal.operationID
            let holder = Mutex<SecretBytes?>(phrase)
            state.busy = true; state.failure = nil
            let current = epoch
            mutation = Task { [weak self, repository, beforeDestructiveAccountAction] in
                defer { holder.withLock { secret in secret?.erase(); secret = nil } }
                await beforeDestructiveAccountAction()
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                let result = await repository.deleteAccount(
                    account: account,
                    authMode: .recoveryPhrase,
                    credentials: { action in
                        guard action == .phrase else { return nil }
                        return holder.withLock { secret in
                            let taken = secret
                            secret = nil
                            return taken
                        }
                    },
                    operationID: opID
                )
                guard !Task.isCancelled, self.epoch == current else { return }
                self.state.busy = false
                switch result {
                case .success:
                    self.state.deleteAccount = nil
                    self.emit(.deleted(deletedName))
                case .failure(let failure):
                    self.state.failure = failure
                    self.state.deleteAccount?.operationID = UUID().uuidString
                }
            }
        case .cancelDeleteAccount:
            if state.deleteAccount?.askingAccountCode == true {
                userDismissedDeleteCode = true
                finishDeleteAccountCode(nil)
            }
            if !state.busy {
                state.deleteAccount = nil
                state.failure = nil
            }
        case .requestUnlinkSelf:
            guard account != nil, !state.busy, !state.unknownMutation, !state.snapshot.localDeviceIsPrimary else { return }
            state.failure = nil
            state.confirmingUnlinkSelf = true
            state.unlinkSelfOfflineForceOffered = false
        case .confirmUnlinkSelf(let allowOfflineForceLocal):
            guard let account, state.confirmingUnlinkSelf, !state.busy else { return }
            clearUsername()
            let unlinkedName = (state.account ?? AccountRecord(id: account, displayName: state.snapshot.displayName ?? "", isLocked: false)).title()
            state.busy = true; state.failure = nil
            let current = epoch
            mutation = Task { [weak self, repository, beforeDestructiveAccountAction] in
                await beforeDestructiveAccountAction()
                guard !Task.isCancelled, let self, self.epoch == current else { return }
                let result = await repository.unlinkSelf(account: account, allowOfflineForceLocal: allowOfflineForceLocal, operationID: UUID().uuidString)
                guard !Task.isCancelled, self.epoch == current else { return }
                self.state.busy = false
                switch result {
                case .success:
                    self.state.confirmingUnlinkSelf = false
                    self.state.unlinkSelfOfflineForceOffered = false
                    self.emit(.unlinked(unlinkedName))
                case .failure(let failure):
                    self.state.failure = failure
                    if failure == .typedRefusal("home_node_unreachable") {
                        self.state.unlinkSelfOfflineForceOffered = true
                    }
                }
            }
        case .cancelUnlinkSelf:
            if !state.busy {
                state.confirmingUnlinkSelf = false
                state.unlinkSelfOfflineForceOffered = false
                state.failure = nil
            }
        case .setDefault(let id):
            // A node whose key changed is never made the default: only an operator key moves it on (onboarding's trust step).
            guard let node = state.snapshot.nodes.first(where: { $0.id == id }), node.enabled, !node.keyChanged else { return }
            dispatch(PendingSettingsMutation(change: .setDefault(node), operationID: UUID().uuidString))
        case .unavailable(let capability): state.failure = repository.unavailable(capability)
        case .dismissModal:
            if state.codePrompt { userDismissedCode = true; finishAccountCode(nil) }
            if state.deleteAccount?.askingAccountCode == true { userDismissedDeleteCode = true; finishDeleteAccountCode(nil) }
            state.pendingRevoke = nil; state.confirmingNetworkingRecovery = false; if !state.busy { state.confirmingSignOut = false; state.changingCode = false; state.confirmingRemoval = false; state.removalAcknowledged = false; state.deleteAccount = nil; state.confirmingUnlinkSelf = false; state.unlinkSelfOfflineForceOffered = false; state.claim = nil }
        case .startClaimUsername:
            guard account != nil, !state.busy else { return }
            state.failure = nil; state.claim = UsernameClaim()
        case .claimNameChanged(let name):
            guard !state.busy, var claim = state.claim, claim.step == .name else { return }
            claim.name = name; state.claim = claim
        case .continueClaimUsername:
            guard !state.busy, var claim = state.claim, claim.step == .name, UsernameInput.name(claim.name) != nil else { return }
            state.failure = nil; claim.step = .phrase; state.claim = claim
        case .cancelClaimUsername:
            if !state.busy { state.claim = nil; state.failure = nil }
        case .conceal:
            // Leaving the active scene closes sensitive sheets (erasing phrase/code inputs) and cancels in-flight claims.
            if state.codePrompt { userDismissedCode = true; finishAccountCode(nil) }
            if state.deleteAccount != nil {
                userDismissedDeleteCode = true
                finishDeleteAccountCode(nil)
                if !state.busy { state.deleteAccount = nil }
            }
            guard state.claim != nil else { return }
            abandonClaim(); state.claim = nil; state.failure = nil
        case .submitClaimUsername(let input):
            guard let account, let claim = state.claim, claim.step == .phrase, !state.busy else { input.erase(); return }
            state.busy = true; state.failure = nil; supersedeUsernameRead()
            let name = claim.name, current = usernameEpoch
            claimTask = Task { [weak self, repository] in
                let result = await repository.claimUsername(account: account, name: name, phrase: input, operationID: UUID().uuidString)
                guard !Task.isCancelled, let self, self.usernameEpoch == current else { return }
                self.claimTask = nil; self.state.busy = false; self.supersedeUsernameRead()
                switch result {
                case .success(let status):
                    self.state.username = status; self.state.claim = nil
                case .failure(let failure):
                    self.state.failure = failure
                    // A name the directory refuses goes back to the name step; a wrong phrase stays on the phrase step.
                    if case .unavailableResource(let key) = failure, key == "username.claim.taken" || key == "username.claim.invalid" {
                        self.state.claim?.step = .name
                    }
                }
            }
        case .refreshUsername:
            guard account != nil, !state.usernameLoading, !state.busy else { return }
            let now = ContinuousClock.now
            if let last = lastUsernameRead, now < last.advanced(by: .seconds(2)) { return }
            readUsername(operationID: state.username?.state == .pending ? state.username?.operationID : nil)
        case .reconcileOriginal(let id):
            if let pending = state.pendingMutation, pending.operationID == id, !state.busy { dispatch(pending, reconciling: true) }
        case .setAvatar(let data):
            guard account != nil, !state.avatarBusy else { return }
            uploadAvatar(data)
        case .requestRemoveAvatar:
            guard account != nil, !state.avatarBusy, state.ownAvatar?.hasAvatar == true else { return }
            state.avatarFailure = nil; state.avatarConflict = false; state.confirmingRemoveAvatar = true
        case .cancelRemoveAvatar:
            state.confirmingRemoveAvatar = false
        case .confirmRemoveAvatar:
            guard account != nil, !state.avatarBusy, state.confirmingRemoveAvatar else { return }
            state.confirmingRemoveAvatar = false
            removeAvatar()
        case .retryAvatarConflict:
            guard account != nil, !state.avatarBusy, state.avatarConflict else { return }
            state.avatarConflict = false; state.avatarFailure = nil
            if let image = pendingAvatarImage {
                uploadAvatar(image)
            } else if pendingAvatarRemove {
                removeAvatar()
            }
        case .disappeared:
            avatarTask?.cancel(); avatarTask = nil; pendingAvatarImage = nil; pendingAvatarRemove = false
            diagnosticExportTask?.cancel(); diagnosticExportTask = nil
            sideTask?.cancel()
            userDismissedCode = true; finishAccountCode(nil)
            userDismissedDeleteCode = true; finishDeleteAccountCode(nil)
            epoch &+= 1; readID &+= 1; watchID &+= 1; read?.cancel(); mutation?.cancel(); observer?.cancel(); observer = nil; pendingRefresh = false
            clearUsername()
            let unknown = state.unknownMutation || state.busy, route = state.route, appearance = state.appearance
            state = SettingsState(route: route); state.appearance = appearance; state.unknownMutation = unknown; state.accountOpen = account != nil
        }
    }
    /// The App lock page reads the SDK's state of the active account (none is read without an open account).
    private func readAppLock() {
        guard let account else { return }
        sideTask?.cancel()
        sideTask = Task { [weak self, repository] in
            let result = await repository.appLock(account: account)
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let record): self.apply(record)
            case .failure(let failure): self.state.failure = failure
            }
        }
    }
    /// Reads open-account messaging reach mode and revision (`account.reach.get`).
    private func readAccountReach(clearFailure: Bool = true) {
        guard let account else { return }
        let current = epoch
        Task { [weak self, repository] in
            let result = await repository.accountReach(account: account)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            switch result {
            case .success(let reach):
                self.state.accountReach = reach
                if clearFailure { self.state.accountReachFailure = nil }
            case .failure: self.state.accountReach = nil
            }
        }
    }
    /// Reads the relay-only call transport setting (`call.settings.get`).
    private func readCallAlwaysRelay(clearFailure: Bool = true) {
        guard let account else { return }
        let current = epoch
        Task { [weak self, repository] in
            let result = await repository.callAlwaysRelay(account: account)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            switch result {
            case .success(let alwaysRelay):
                self.state.callAlwaysRelay = alwaysRelay
                if clearFailure { self.state.callAlwaysRelayFailure = nil }
            case .failure: self.state.callAlwaysRelay = nil
            }
        }
    }
    /// Stores the SDK's app-lock state and the monotonic moment its account-code wait ends. Nothing else is kept.
    private func apply(_ record: AppLockRecord) {
        state.appLock = record
        state.codeRetryDeadline = record.codeRetryAfterSeconds.map { ContinuousClock.now.advanced(by: .seconds(Int(min($0, 86_400)))) }
    }
    /// A change that lowers the lock's strength: the lock is on and it is turned off, or its timeout gets longer.
    private func weakensAppLock(enabled: Bool, timeout: UInt64) -> Bool {
        guard let record = state.appLock, record.enabled else { return false }
        return !enabled || timeout > record.timeoutMilliseconds
    }
    /// The account-code checks are throttled (the wait has not ended) or used up. Strengthening is never blocked.
    private var appLockCodeBlocked: Bool {
        if state.appLock?.codeAttemptsExhausted == true { return true }
        guard let deadline = state.codeRetryDeadline else { return false }
        return ContinuousClock.now < deadline
    }
    /// Core asked for the account code of a weakening change: the sheet opens and the answer is the code, or nil when
    /// the sheet is closed, times out or the screen leaves. One request is open at a time; core never gets a second.
    private func answerAccountCode(_ action: CredentialAction) async -> SecretBytes? {
        guard action == .unlock, account != nil, codeAnswer == nil else { return nil }
        return await withCheckedContinuation { continuation in
            codeAnswer = continuation
            state.codePrompt = true
            codeTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.finishAccountCode(nil)
            }
        }
    }
    /// Closes the code sheet and resumes the open request once. A secret that finds no request is erased.
    private func finishAccountCode(_ secret: SecretBytes?) {
        codeTimer?.cancel(); codeTimer = nil
        state.codePrompt = false
        guard let continuation = codeAnswer else { secret?.erase(); return }
        codeAnswer = nil
        continuation.resume(returning: secret)
    }
    /// Opens the manual 6-digit account code keypad inside the Delete Account modal when Route A biometric
    /// unseal is unavailable, declined, or failed.
    private func answerDeleteAccountCode() async -> SecretBytes? {
        guard account != nil, state.deleteAccount != nil, deleteCodeAnswer == nil else { return nil }
        return await withCheckedContinuation { continuation in
            deleteCodeAnswer = continuation
            state.deleteAccount?.askingAccountCode = true
            deleteCodeTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.finishDeleteAccountCode(nil)
            }
        }
    }
    /// Closes the manual delete-account code prompt and resumes Core's credential callback once.
    private func finishDeleteAccountCode(_ secret: SecretBytes?) {
        deleteCodeTimer?.cancel(); deleteCodeTimer = nil
        state.deleteAccount?.askingAccountCode = false
        guard let continuation = deleteCodeAnswer else { secret?.erase(); return }
        deleteCodeAnswer = nil
        continuation.resume(returning: secret)
    }
    /// The username row asks the username directory (`username.status`): the claimed name, or the
    /// directory's refusal as an honest unavailable state.
    private func readUsername(operationID: String? = nil) {
        guard let account else { return }
        state.failure = nil; state.usernameLoading = true; lastUsernameRead = ContinuousClock.now
        let current = usernameEpoch
        usernameTicket &+= 1; let ticket = usernameTicket
        usernameRead?.cancel()
        usernameRead = Task { [weak self, repository] in
            let result = await repository.username(account: account, operationID: operationID)
            guard let self, !Task.isCancelled, self.usernameEpoch == current, self.usernameTicket == ticket else { return }
            self.usernameRead = nil; self.state.usernameLoading = false
            switch result {
            case .success(let status): self.state.username = status
            case .failure(let failure): self.state.failure = failure
            }
        }
    }
    /// Drops any username status read in flight: its reply no longer describes the page.
    private func supersedeUsernameRead() {
        usernameTicket &+= 1; usernameRead?.cancel(); usernameRead = nil; state.usernameLoading = false
    }
    /// Cancels a claim in flight. Its reply is dropped by the epoch and cancellation guards, so the page must not stay busy for it.
    private func abandonClaim() {
        guard claimTask != nil else { return }
        claimTask?.cancel(); claimTask = nil; state.busy = false
    }
    /// Drops the claim sheet and the username status of the account being locked, signed out or removed.
    /// A claim still running is cancelled and releases the busy state, so the lock, sign-out or removal that follows runs.
    private func clearUsername() {
        usernameEpoch &+= 1; abandonClaim(); sideTask?.cancel(); supersedeUsernameRead()
        state.claim = nil; state.username = nil
    }
    private func dispatch(_ attempt: PendingSettingsMutation, reconciling: Bool = false) {
        guard !state.busy, reconciling || !state.unknownMutation else { return }
        readID &+= 1; read?.cancel(); state.loading = false; state.busy = true; let current = epoch
        // The name for the removal toast is read before the call: the account is gone afterwards.
        let removedName = (state.account ?? AccountRecord(id: account ?? "", displayName: "", isLocked: false)).title()
        mutation = Task { [weak self, repository, account] in
            let result = await repository.mutate(account: account, change: attempt.change, operationID: attempt.operationID)
            let pending = await repository.pending(account: account)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            self.state.busy = false; self.state.pendingMutation = pending; self.state.unknownMutation = pending != nil
            switch result {
            case .success:
                self.state.failure = nil
                self.state.pendingRevoke = nil; self.state.confirmingSignOut = false; self.state.confirmingRemoval = false; self.state.removalAcknowledged = false
                switch attempt.change {
                case .removeLocal:
                    self.emit(.removed(removedName))
                case .lock, .signOut:
                    self.emit(.locked)
                case .revoke(let device):
                    let leavingRoute = self.state.route == .device(device.id) || self.state.route == .deviceDetails(device.id)
                    if leavingRoute {
                        self.observer?.cancel(); self.observer = nil; self.state.attended = false; self.pendingRefresh = false
                    }
                    self.emit(.deviceRevoked(device.id))
                    if !leavingRoute { self.refresh() }
                case .retention, .setDefault, .requestPolicy:
                    self.refresh()
                }
            case .failure(let failure): self.state.failure = failure; self.state.unknownMutation = pending != nil || failure == .outcomeUnknown || failure == .offline
            }
        }
    }
    private enum Completion: Sendable { case updated, locked, appearance(AppearanceMode), failure(AppFailure) }
    private nonisolated static func completion(_ result: RepositoryResult<Void>) -> Completion { switch result { case .success: .updated; case .failure(let failure): .failure(failure) } }
    private func mutate(_ operation: @escaping @Sendable () async -> Completion) {
        guard !state.busy, !state.unknownMutation else { return }
        let current = epoch; state.busy = true; state.failure = nil
        mutation = Task { [weak self] in
            let result = await operation()
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            self.state.busy = false
            switch result {
            case .updated: self.state.pendingRevoke = nil; self.refresh()
            case .locked: self.state.snapshot = SettingsSnapshot(); self.emit(.locked)
            case .appearance(let mode): self.state.appearance = mode; self.emit(.appearanceChanged(mode))
            case .failure(let failure): self.state.failure = failure; self.state.unknownMutation = failure == .outcomeUnknown
            }
        }
    }
    private func refresh() {
        readID &+= 1; let current = readID; read?.cancel()
        if state.hasLoaded {
            state.refreshing = true
        } else {
            state.loading = true
        }
        read = Task { [weak self, repository, preferences, account] in
            let snapshot = await repository.snapshot(account: account)
            let pending = await repository.pending(account: account)
            let appearance = await preferences.appearance()
            guard !Task.isCancelled, let self, self.readID == current else { return }
            self.state.loading = false; self.state.refreshing = false; self.state.hasLoaded = true
            self.state.appearance = appearance; self.state.pendingMutation = pending; self.state.unknownMutation = pending != nil
            switch snapshot {
            case .success(let value):
                self.state.snapshot = value
                self.state.retentionSeconds = value.retentionSeconds ?? self.state.retentionSeconds
                if let pendingRevoke = self.state.pendingRevoke {
                    if let current = value.devices.first(where: { $0.id == pendingRevoke.id }), self.state.canRevoke(current) {
                        self.state.pendingRevoke = current
                    } else {
                        self.state.pendingRevoke = nil
                    }
                }
            case .failure(let failure): self.state.failure = failure; if failure == .locked { self.state.snapshot = SettingsSnapshot() } }

            if self.pendingRefresh { self.pendingRefresh = false; self.refresh() }
        }
    }
    private func observe() {
        guard observer == nil, let account else { return }; watchID &+= 1; let current = watchID
        observer = Task { [weak self, repository] in
            let observation = await repository.observe(account: account)
            for await event in observation.stream {
                guard !Task.isCancelled, let self else { break }
                switch event {
                case .invalidated:
                    self.state.attended = true
                    if self.state.loading || self.state.refreshing { self.pendingRefresh = true } else { self.refresh() }
                    if (self.state.route == .account || self.state.route == .settings) && !self.state.avatarBusy {
                        self.readOwnAvatar()
                    }
                case .failed(let failure): self.state.attended = false; self.state.failure = failure
                }
            }
            await observation.stop(); if let self, self.watchID == current { self.observer = nil; self.state.attended = false }
        }
    }
    public func settle() async { await mutation?.value; await read?.value; await avatarTask?.value; await diagnosticExportTask?.value }
    deinit { read?.cancel(); mutation?.cancel(); observer?.cancel(); avatarTask?.cancel(); diagnosticExportTask?.cancel() }

    private func readOwnAvatar() {
        guard let account else { return }
        let current = epoch
        avatarTask?.cancel()
        avatarTask = Task { [weak self, avatars] in
            let result = await avatars.ownAvatar(account: account, includeBytes: true)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            if case .success(let record) = result {
                self.state.ownAvatar = record
            }
        }
    }

    private func uploadAvatar(_ data: Data) {
        guard let account else { return }
        let expected = state.ownAvatar?.revision
        pendingAvatarImage = data; pendingAvatarRemove = false
        state.avatarBusy = true; state.avatarFailure = nil; state.avatarConflict = false
        let current = epoch
        avatarTask?.cancel()
        avatarTask = Task { [weak self, avatars] in
            let result = await avatars.setOwnAvatar(account: account, imageData: data, expectedRevision: expected, operationID: UUID().uuidString)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            self.state.avatarBusy = false
            switch result {
            case .success(let record):
                self.pendingAvatarImage = nil
                self.state.ownAvatar = record
                self.state.avatarFailure = nil
                self.state.avatarConflict = false
            case .failure(let failure):
                self.state.avatarFailure = failure
                if case .unavailableResource(let key) = failure, key == "avatar.error.conflict" {
                    self.state.avatarConflict = true
                    if case .success(let fresh) = await avatars.ownAvatar(account: account, includeBytes: true),
                       !Task.isCancelled, self.epoch == current {
                        self.state.ownAvatar = fresh
                    }
                } else {
                    self.pendingAvatarImage = nil
                }
            }
        }
    }

    private func removeAvatar() {
        guard let account, let expected = state.ownAvatar?.revision else { return }
        pendingAvatarImage = nil; pendingAvatarRemove = true
        state.avatarBusy = true; state.avatarFailure = nil; state.avatarConflict = false
        let current = epoch
        avatarTask?.cancel()
        avatarTask = Task { [weak self, avatars] in
            let result = await avatars.removeOwnAvatar(account: account, expectedRevision: expected, operationID: UUID().uuidString)
            guard !Task.isCancelled, let self, self.epoch == current else { return }
            self.state.avatarBusy = false
            switch result {
            case .success(let record):
                self.pendingAvatarRemove = false
                self.state.ownAvatar = record
                self.state.avatarFailure = nil
                self.state.avatarConflict = false
            case .failure(let failure):
                self.state.avatarFailure = failure
                if case .unavailableResource(let key) = failure, key == "avatar.error.conflict" {
                    self.state.avatarConflict = true
                    if case .success(let fresh) = await avatars.ownAvatar(account: account, includeBytes: true),
                       !Task.isCancelled, self.epoch == current {
                        self.state.ownAvatar = fresh
                    }
                } else {
                    self.pendingAvatarRemove = false
                }
            }
        }
    }
}
