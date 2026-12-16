// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation

enum CallDurationFormatter {
    static func elapsed(seconds: Int64, locale: Locale) -> String {
        let clamped = max(0, seconds)
        if clamped >= 3600 {
            return Duration.seconds(clamped).formatted(
                .time(pattern: .hourMinuteSecond(padHourToLength: 1)).locale(locale)
            )
        }
        return Duration.seconds(clamped).formatted(
            .time(pattern: .minuteSecond(padMinuteToLength: 2)).locale(locale)
        )
    }
}
