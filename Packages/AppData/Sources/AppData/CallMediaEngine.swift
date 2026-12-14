// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RamfluxCore

/// What a call media engine can drive on this device. The call screens show a control only
/// when its capability is present.
public struct CallMediaCapabilities: Equatable, Sendable {
    public var audio: Bool
    public var video: Bool
    public var cameraSwitch: Bool
    public var speakerRoute: Bool
    public init(audio: Bool, video: Bool = false, cameraSwitch: Bool = false, speakerRoute: Bool = false) {
        self.audio = audio; self.video = video; self.cameraSwitch = cameraSwitch; self.speakerRoute = speakerRoute
    }
}

/// Whether the engine can carry a call. Invite and answer are sent only while it is available.
public enum CallMediaAvailability: Equatable, Sendable {
    case available(CallMediaCapabilities)
    case unavailable(AppFailure)
    public var capabilities: CallMediaCapabilities? { if case .available(let value) = self { value } else { nil } }
    public var failure: AppFailure? { if case .unavailable(let value) = self { value } else { nil } }
}

public enum CallAudioRoute: String, Equatable, Sendable { case receiver, speaker, bluetooth, wired }

/// Closed route enum accepted by Core `call.media.audio_route`.
public enum CallMediaSDKRoute: String, Equatable, Sendable {
    case unavailable, receiver, speaker, wired

    public static func from(_ route: CallAudioRoute) -> Self {
        switch route {
        case .receiver: .receiver
        case .speaker: .speaker
        case .wired, .bluetooth: .wired
        }
    }
}

/// Closed AEC enum accepted by Core `call.media.audio_route`.
/// Receiver and speaker require `.enabled` (voice processing IO); wired may use `.bypassed`.
public enum CallMediaSDKAEC: String, Equatable, Sendable {
    case unavailable, enabled, bypassed

    public static func forRoute(_ route: CallMediaSDKRoute, voiceProcessingEnabled: Bool) -> Self {
        switch route {
        case .unavailable: .unavailable
        case .wired: .bypassed
        case .receiver, .speaker: voiceProcessingEnabled ? .enabled : .unavailable
        }
    }
}

/// Closed microphone permission enum accepted by Core `call.media.audio_route`.
public enum CallMediaSDKPermission: String, Equatable, Sendable {
    case unknown, granted, denied

    public static func from(_ status: MicrophoneStatus) -> Self {
        switch status {
        case .granted: .granted
        case .denied: .denied
        case .undetermined, .unavailable: .unknown
        }
    }
}

/// Strict decimal-string JSON request builders for Core `call.media.*` (`#[serde(deny_unknown_fields)]`).
public enum CallMediaContract {
    public static func openBody(callID: String, expectedSeq: UInt64) -> JSONValue {
        .object([
            "call_id": .string(callID),
            "expected_seq": .string(String(expectedSeq)),
        ])
    }

    public static func tokenBody(mediaToken: UInt64) -> JSONValue {
        .object([
            "media_token": .string(String(mediaToken)),
        ])
    }

    public static func mutedBody(mediaToken: UInt64, ioGeneration: UInt64, muted: Bool) -> JSONValue {
        .object([
            "media_token": .string(String(mediaToken)),
            "io_generation": .string(String(ioGeneration)),
            "muted": .bool(muted),
        ])
    }

    public static func audioActiveBody(mediaToken: UInt64, ioGeneration: UInt64, active: Bool) -> JSONValue {
        .object([
            "media_token": .string(String(mediaToken)),
            "io_generation": .string(String(ioGeneration)),
            "active": .bool(active),
        ])
    }

    public static func audioRouteBody(
        mediaToken: UInt64,
        ioGeneration: UInt64,
        routeGeneration: UInt64,
        route: CallMediaSDKRoute,
        aec: CallMediaSDKAEC,
        microphonePermission: CallMediaSDKPermission
    ) -> JSONValue {
        .object([
            "media_token": .string(String(mediaToken)),
            "io_generation": .string(String(ioGeneration)),
            "route_generation": .string(String(routeGeneration)),
            "route": .string(route.rawValue),
            "aec": .string(aec.rawValue),
            "microphone_permission": .string(microphonePermission.rawValue),
        ])
    }
}

/// Whole `M` row returned by every `call.media.*` control and by `call.media.changed`.
/// `mediaToken` is redacted from descriptions so it is never logged.
public struct CallMediaView: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let callID: String
    public let callSeq: UInt64
    public let mediaToken: UInt64
    public let ioGeneration: UInt64
    public let statusRevision: UInt64
    public let phase: String
    public let authorized: Bool
    public let gateReason: String?
    public let audioActive: Bool
    public let muted: Bool
    public let routeGeneration: UInt64
    public let route: CallMediaSDKRoute
    public let aec: CallMediaSDKAEC
    public let microphonePermission: CallMediaSDKPermission

    public var description: String {
        "CallMediaView(callID: \(callID), phase: \(phase), authorized: \(authorized), audioActive: \(audioActive), muted: \(muted), ioGeneration: \(ioGeneration))"
    }
    public var debugDescription: String { description }

    public init(
        callID: String,
        callSeq: UInt64,
        mediaToken: UInt64,
        ioGeneration: UInt64,
        statusRevision: UInt64,
        phase: String,
        authorized: Bool,
        gateReason: String?,
        audioActive: Bool,
        muted: Bool,
        routeGeneration: UInt64,
        route: CallMediaSDKRoute,
        aec: CallMediaSDKAEC,
        microphonePermission: CallMediaSDKPermission
    ) {
        self.callID = callID
        self.callSeq = callSeq
        self.mediaToken = mediaToken
        self.ioGeneration = ioGeneration
        self.statusRevision = statusRevision
        self.phase = phase
        self.authorized = authorized
        self.gateReason = gateReason
        self.audioActive = audioActive
        self.muted = muted
        self.routeGeneration = routeGeneration
        self.route = route
        self.aec = aec
        self.microphonePermission = microphonePermission
    }

    public static func parse(_ body: JSONValue) throws -> CallMediaView {
        guard let callID = body["call_id"]?.string, !callID.isEmpty,
              let callSeq = decimalU64(body["call_seq"]),
              let mediaToken = decimalU64(body["media_token"]), mediaToken != 0,
              let ioGeneration = decimalU64(body["io_generation"]),
              let statusRevision = decimalU64(body["status_revision"]),
              let phase = body["phase"]?.string,
              let authorized = body["authorized"]?.bool,
              let audioActive = body["audio_active"]?.bool,
              let muted = body["muted"]?.bool,
              let routeGeneration = decimalU64(body["route_generation"]),
              let routeRaw = body["route"]?.string, let route = CallMediaSDKRoute(rawValue: routeRaw),
              let aecRaw = body["aec"]?.string, let aec = CallMediaSDKAEC(rawValue: aecRaw),
              let permRaw = body["microphone_permission"]?.string, let perm = CallMediaSDKPermission(rawValue: permRaw) else {
            throw AppFailure.invalidData
        }
        return CallMediaView(
            callID: callID,
            callSeq: callSeq,
            mediaToken: mediaToken,
            ioGeneration: ioGeneration,
            statusRevision: statusRevision,
            phase: phase,
            authorized: authorized,
            gateReason: body["gate_reason"]?.string,
            audioActive: audioActive,
            muted: muted,
            routeGeneration: routeGeneration,
            route: route,
            aec: aec,
            microphonePermission: perm
        )
    }

    /// Maps the SDK `M` row to the UI-facing `CallMediaState`.
    public var mediaState: CallMediaState {
        switch phase {
        case "closed":
            return .stopped
        case "failed":
            return .failed(.relayUnreachable)
        default:
            if authorized {
                return audioActive ? .connected : .starting
            }
            switch gateReason {
            case "lease_unavailable", "gateway_hold", "resync_required":
                return .reconnecting
            case "permission_denied", "route_unavailable":
                return .failed(.deviceUnavailable)
            case "terminal":
                return .stopped
            default:
                return .starting
            }
        }
    }

    private static func decimalU64(_ value: JSONValue?) -> UInt64? {
        switch value {
        case .string(let text): UInt64(text)
        case .unsigned(let n): n
        case .number(let n): UInt64(exactly: n)
        default: nil
        }
    }
}

/// A user control applied to the running media session of one call.
public enum CallMediaControl: Equatable, Sendable {
    case mute(Bool)
    case route(CallAudioRoute)
    case camera(Bool)
    case switchCamera
}

public enum CallMediaFailure: String, Equatable, Sendable {
    /// The relay stopped answering; the engine may recover within the lease.
    case relayUnreachable = "relay_unreachable"
    /// The relay refused the token or the peer's frames failed authentication.
    case refused
    /// The microphone, speaker or camera could not be opened.
    case deviceUnavailable = "device_unavailable"
    /// The session material could not be read.
    case invalidMaterial = "invalid_material"
    case unknown
}

public enum CallMediaState: Equatable, Sendable {
    case starting
    case connected
    /// Media stopped flowing; the call is still live in signalling (MOB-K05).
    case reconnecting
    case stopped
    case failed(CallMediaFailure)
}

public enum CallMediaEvent: Equatable, Sendable {
    case state(callID: String, CallMediaState)
    /// Linear levels in 0...1 for the local microphone and the remote stream.
    case audioLevel(callID: String, local: Float, remote: Float)
    case remoteVideo(callID: String, active: Bool)
    case muted(callID: String, Bool)
    case route(callID: String, CallAudioRoute)
}

public enum CallVideoSlot: Equatable, Sendable { case local, remote }

/// A platform view the engine renders video into. The call screen owns it and attaches it
/// to a slot; the engine draws into it on the main actor and must not retain it after
/// `attach(nil, ...)` or `stop(callID:)`.
@MainActor public protocol CallVideoSurface: AnyObject {}

/// The in-process call media engine boundary (`call.media.*` + C ABI v2 SPSC PCM).
/// Every method is safe to call for a call the engine does not own (no effect).
public protocol CallMediaEngine: Sendable {
    /// Synchronous and cheap; read before every invite or answer and by the call screens.
    func availability() -> CallMediaAvailability
    /// Opens or attaches to the in-process SDK media session for `call` (`connecting` or `active`).
    func open(account: String, call: CallRecord) async -> RepositoryResult<Void>
    /// Stops audio I/O and closes the SDK media session for `callID`.
    func stop(callID: String) async
    func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void>
    /// The system audio session was activated or deactivated (by CallKit or an interruption).
    /// Audio I/O may run only while it is active.
    func audioSession(active: Bool) async
    /// Reports an OS-initiated audio route change (e.g., headphones plugged/unplugged).
    func audioRouteChanged(_ route: CallAudioRoute) async
    /// Notifies the media engine that peer video signaling toggled (used to flush stale remote frames on off).
    func peerVideoChanged(callID: String, enabled: Bool) async
    /// A new stream of state, level and video events for every call the engine owns.
    func events() -> AsyncStream<CallMediaEvent>
    /// Attaches (or detaches with nil) the view that shows a slot's video for a call.
    @MainActor func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String)
}

public extension CallMediaEngine {
    func audioRouteChanged(_ route: CallAudioRoute) async {}
    func peerVideoChanged(callID: String, enabled: Bool) async {}
}

/// Fallback engine used in source-only / unavailable builds and unit tests that exercise refusal paths.
public struct RefusingCallMediaEngine: CallMediaEngine {
    public init() {}
    public func availability() -> CallMediaAvailability { .unavailable(.unavailableResource("calls.audioUnavailable")) }
    public func open(account: String, call: CallRecord) async -> RepositoryResult<Void> { .failure(.unavailableResource("calls.audioUnavailable")) }
    public func stop(callID: String) async {}
    public func control(_ control: CallMediaControl, callID: String) async -> RepositoryResult<Void> { .failure(.unavailableResource("calls.audioUnavailable")) }
    public func audioSession(active: Bool) async {}
    public func events() -> AsyncStream<CallMediaEvent> { AsyncStream { $0.finish() } }
    @MainActor public func attach(_ surface: (any CallVideoSurface)?, slot: CallVideoSlot, callID: String) {}
}
