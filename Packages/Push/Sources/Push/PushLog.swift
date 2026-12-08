// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import os

/// Loggers of the push path. Subsystem `org.ramflux.push`; messages are fixed codes only, never a token, route tag,
/// wake id, account id or text.
public enum PushLog {
    public static let subsystem = "org.ramflux.push"
    public static let nse = Logger(subsystem: subsystem, category: "nse")
    public static let token = Logger(subsystem: subsystem, category: "token")
    public static let wake = Logger(subsystem: subsystem, category: "wake")
    public static let call = Logger(subsystem: subsystem, category: "call")
    public static let route = Logger(subsystem: subsystem, category: "route")
}
