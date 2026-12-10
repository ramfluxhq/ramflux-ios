// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public struct CallSignalAttempt: Equatable, Sendable {
    public let expected: CallRecord
    public let signal: CallSignal
    public let operationID: String
    public let video: Bool
    public init(expected: CallRecord, signal: CallSignal, operationID: String, video: Bool = false) {
        self.expected = expected; self.signal = signal; self.operationID = operationID; self.video = video
    }
}
