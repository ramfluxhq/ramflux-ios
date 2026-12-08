// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
public struct CallSignalArguments: Equatable, Sendable {
    public let expected: CallRecord
    public let signal: CallSignal
    public let video: Bool
    public init(expected: CallRecord, signal: CallSignal, video: Bool = false) {
        self.expected = expected; self.signal = signal; self.video = video
    }
}
