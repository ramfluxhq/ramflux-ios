// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public struct CallRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let conversationID: String
    public let peerID: String
    public let direction: CallDirection
    public let phase: CallPhase
    public let endReason: String?
    public let failureReason: CallFailureReason?
    public let peerReason: CallFailureReason?
    public let sequence: UInt64
    public let mediaGeneration: UInt64
    public let createdAt: Int64
    public let answeredAt: Int64?
    public let endedAt: Int64?
    public let videoOffered: Bool
    public let videoNegotiated: Bool
    public let localVideoEnabled: Bool
    public let peerVideoEnabled: Bool
    public var canDecline: Bool { direction == .incoming && phase == .incomingRinging }
    public var canHangup: Bool { [.outgoingRinging, .incomingRinging, .connecting, .active].contains(phase) }
    /// Seconds between answer and end, when the SDK reports both.
    public var duration: Int64? { if let answeredAt, let endedAt, endedAt >= answeredAt { endedAt - answeredAt } else { nil } }
    public init(id: String, conversationID: String, peerID: String, direction: CallDirection, phase: CallPhase, endReason: String? = nil, failureReason: CallFailureReason? = nil, peerReason: CallFailureReason? = nil, sequence: UInt64, mediaGeneration: UInt64 = 0, createdAt: Int64, answeredAt: Int64? = nil, endedAt: Int64? = nil, videoOffered: Bool = false, videoNegotiated: Bool = false, localVideoEnabled: Bool = false, peerVideoEnabled: Bool = false) {
        self.id = id; self.conversationID = conversationID; self.peerID = peerID; self.direction = direction; self.phase = phase; self.endReason = endReason; self.failureReason = failureReason; self.peerReason = peerReason; self.sequence = sequence; self.mediaGeneration = mediaGeneration; self.createdAt = createdAt; self.answeredAt = answeredAt; self.endedAt = endedAt; self.videoOffered = videoOffered; self.videoNegotiated = videoNegotiated; self.localVideoEnabled = localVideoEnabled; self.peerVideoEnabled = peerVideoEnabled
    }
}
