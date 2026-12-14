// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Darwin

/// Installs the default public Central push centre verifying pins before Core opens a client or
/// performs a wake fetch. Uses `setenv(..., ..., 0)` so any explicit environment override wins.
public enum PushCentreDefaults {
    public static let centreIDEnv = "RAMFLUX_PUSH_CENTRE_ID"
    public static let verifyKeysEnv = "RAMFLUX_PUSH_KEYSET_VERIFY_KEYS"
    public static let defaultCentreID = "rfc-prod"
    public static let defaultVerifyKeys = "ks-2026-12:XRIQVxgw0gXQu4Mxg7UhRHAZP5Wa-FyzPY2X0OTP5qE"

    public static func installIfUnset() {
        setenv(centreIDEnv, defaultCentreID, 0)
        setenv(verifyKeysEnv, defaultVerifyKeys, 0)
    }
}
