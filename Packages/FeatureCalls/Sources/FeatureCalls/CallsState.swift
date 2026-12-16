// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import AppData

/// Shared mid-call video availability rules for voice-initiated upgrade and video-declined calls.
enum CallVideoPolicy {
    /// True when the call is active and a video offer was explicitly answered audio-only.
    static func isVideoDeclined(_ row: CallRecord) -> Bool {
        row.phase == .active && row.videoOffered && !row.videoNegotiated
    }

    /// True when tapping Video to turn ON the local camera is allowed:
    /// the call must be active (`inCall`), the engine must support video, and video must not
    /// have been explicitly declined (`!(videoOffered && !videoNegotiated)`). Voice-initiated
    /// calls (`videoOffered == false`) may upgrade mid-call once active.
    static func canEnableCamera(
        stage: CallStage?,
        row: CallRecord,
        capabilities: CallMediaCapabilities?
    ) -> Bool {
        guard stage == .inCall,
              row.phase == .active,
              capabilities?.video == true else { return false }
        return !(row.videoOffered && !row.videoNegotiated)
    }

    /// True when the Video toggle control should be enabled (turning an active camera off,
    /// or turning the camera on under `canEnableCamera`).
    static func isToggleEnabled(
        stage: CallStage?,
        row: CallRecord,
        capabilities: CallMediaCapabilities?,
        camera: Bool,
        terminalDisabled: Bool = false
    ) -> Bool {
        guard !terminalDisabled, capabilities?.video == true else { return false }
        if camera { return row.phase == .active }
        return canEnableCamera(stage: stage, row: row, capabilities: capabilities)
    }

    /// True when the remote video surface should stay mounted so mid-call upgrades render
    /// the peer's initial IDR/CONFIG keyframe without dropping frames.
    static func shouldMountRemoteSurface(
        stage: CallStage?,
        row: CallRecord,
        capabilities: CallMediaCapabilities?,
        remoteVideo: Bool,
        camera: Bool
    ) -> Bool {
        guard capabilities?.video == true,
              let stage,
              [.connecting, .inCall, .connectionLost].contains(stage) else { return false }
        if remoteVideo || camera || row.videoNegotiated { return true }
        return !row.videoOffered
    }

    /// Accessibility hint explaining why the Video toggle is disabled, if applicable.
    static func toggleHint(
        row: CallRecord,
        capabilities: CallMediaCapabilities?,
        copy: (String) -> String
    ) -> String {
        if isVideoDeclined(row) {
            return copy("video.voiceOnlyHint")
        }
        if capabilities?.video != true {
            return copy("control.unsupported")
        }
        return ""
    }
}

/// What the call screen shows for the selected call (boards MOB-K01–K05, K08, K09).
public enum CallStage: Equatable, Sendable {
    case outgoing, incoming, connecting, inCall, connectionLost, ended, failed
}

public struct CallsState: Equatable, Sendable {
    /// History rows kept in memory at most (older pages are dropped from the window).
    public static let window = 2_000
    public var accountID = ""
    public var mode: CallsMode = .history
    public var calls: [CallRecord] = []
    public var visibleCalls: [CallRecord] = []
    public var nextCursor: String?
    public var selected: CallRecord?
    public var names: [String: String] = [:]
    public var dialPeerName: String? = nil
    public var avatars: [String: Data] = [:]
    public var microphone: MicrophoneStatus = .unavailable
    public var query = ""
    public var loading = false
    public var busy = false
    public var fresh = false
    public var failure: AppFailure?
    public var pending: CallSignalAttempt?
    /// The engine's answer; invite and answer are offered only while it is available.
    public var media: CallMediaAvailability = RefusingCallMediaEngine().availability()
    public var mediaState: CallMediaState?
    public var muted = false
    public var route: CallAudioRoute = .receiver
    public var camera = false
    public var remoteVideo = false
    public var preferVideo = false
    public var autoDial = false
    /// A device permission the user declined for the action they asked for (MOB-K04).
    public var permissionNeeded: DevicePermission?
    public var audioFailure: AppFailure? { media.failure }
    public var canCall: Bool { media.capabilities?.audio == true }
    public var canVideoCall: Bool { media.capabilities?.audio == true && media.capabilities?.video == true }
    public var canDecline: Bool { fresh && selected?.canDecline == true && !busy && pending == nil }
    public var canHangup: Bool { fresh && selected?.canHangup == true && !busy && pending == nil }
    public var canAnswer: Bool { canDecline && canCall }
    public var canToggleVideo: Bool {
        guard let row = selected else { return false }
        return CallVideoPolicy.isToggleEnabled(
            stage: stage,
            row: row,
            capabilities: media.capabilities,
            camera: camera
        )
    }
    public var stage: CallStage? {
        guard let row = selected else { return nil }
        switch row.phase {
        case .outgoingRinging: return .outgoing
        case .incomingRinging: return .incoming
        case .connecting: return .connecting
        case .active:
            if case .failed(let reason)? = mediaState {
                return reason == .deviceUnavailable ? .failed : .connectionLost
            }
            if mediaState == .reconnecting { return .connectionLost }
            if mediaState == .starting { return .connecting }
            if mediaState == .connected || row.answeredAt != nil { return .inCall }
            return .connecting
        case .ended: return row.endReason == "failed" ? .failed : .ended
        case .unknown: return nil
        }
    }
    public init(mode: CallsMode = .history, preferVideo: Bool = false, dialPeerName: String? = nil, autoDial: Bool = false) { self.mode = mode; self.preferVideo = preferVideo; self.dialPeerName = dialPeerName; self.autoDial = autoDial }
}
