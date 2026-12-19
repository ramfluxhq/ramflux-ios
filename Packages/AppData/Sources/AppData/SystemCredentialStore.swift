// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import LocalAuthentication
import Security
import RamfluxCore

/// Hardware biometric capability reported by the local device.
public enum BiometricKind: String, Equatable, Sendable {
    case none, faceID, touchID, opticID
    public var isAvailable: Bool { self != .none }
}

/// Typed outcome for OS-managed credential operations (iCloud Keychain backup and biometric unlock).
public enum SystemCredentialError: Error, Equatable, Sendable {
    case cancelled
    case notAvailable
    case notFound
    case saveFailed
    case loadFailed
    case authenticationFailed

    public var failureKey: String {
        switch self {
        case .cancelled: "credential.error.cancelled"
        case .notAvailable: "credential.error.notAvailable"
        case .notFound: "credential.error.notFound"
        case .saveFailed: "credential.error.saveFailed"
        case .loadFailed: "credential.error.loadFailed"
        case .authenticationFailed: "credential.error.authenticationFailed"
        }
    }
}

/// OS credential boundary for:
/// - Route B: iCloud Keychain recovery phrase backup (`org.ramflux.recovery`, `kSecAttrSynchronizable = true`).
/// - Route A: Device-only hardware biometric unlock (`org.ramflux.biometric-unlock`, `.biometryCurrentSet`).
/// Secret bytes are zeroized immediately after every Keychain call and are never logged.
public protocol SystemCredentialStoring: Sendable {
    var biometricKind: BiometricKind { get }
    func saveRecoveryPhrase(_ phrase: SecretBytes, accountName: String, prompt: String) async -> Result<Void, SystemCredentialError>
    func loadRecoveryPhrase(accountHint: String?, prompt: String) async -> Result<SecretBytes, SystemCredentialError>
    func hasBiometricUnlock(accountID: String) -> Bool
    func authenticateBiometrics(prompt: String) async -> Result<Void, SystemCredentialError>
    func saveBiometricUnlockCode(_ code: SecretBytes, accountID: String) async -> Result<Void, SystemCredentialError>
    func loadBiometricUnlockCode(accountID: String, prompt: String) async -> Result<SecretBytes, SystemCredentialError>
    func deleteBiometricUnlockCode(accountID: String)
}

/// Default live implementation backed by `LocalAuthentication` and Apple Keychain Services.
public final class SystemCredentialStore: SystemCredentialStoring {
    public static let recoveryService = "org.ramflux.recovery"
    public static let biometricUnlockService = "org.ramflux.biometric-unlock"
    private static let fallbackRecoveryAccount = "ramflux-recovery"

    public init() {}

    public var biometricKind: BiometricKind {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .none
        }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        default: return .none
        }
    }

    public func saveRecoveryPhrase(_ phrase: SecretBytes, accountName: String, prompt: String) async -> Result<Void, SystemCredentialError> {
        defer { phrase.erase() }
        // Confirm device owner before writing the recovery phrase to iCloud Keychain when passcode/biometrics exist.
        let authResult = await evaluateOwnerIfAvailable(prompt: prompt)
        if case .failure(let error) = authResult { return .failure(error) }

        var rawData: Data?
        do {
            rawData = try phrase.consume { buffer in Data(buffer) }
        } catch {
            return .failure(.saveFailed)
        }
        guard var secretData = rawData, !secretData.isEmpty else { return .failure(.saveFailed) }
        defer { Self.zero(&secretData) }

        let trimmed = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        let accountKey = trimmed.isEmpty ? Self.fallbackRecoveryAccount : String(trimmed.prefix(128))

        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.recoveryService,
            kSecAttrAccount as String: accountKey,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        _ = SecItemDelete(deleteQuery as CFDictionary)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.recoveryService,
            kSecAttrAccount as String: accountKey,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: secretData,
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else { return .failure(.saveFailed) }
        return .success(())
    }

    public func loadRecoveryPhrase(accountHint: String?, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        let authResult = await evaluateOwnerIfAvailable(prompt: prompt)
        if case .failure(let error) = authResult { return .failure(error) }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.recoveryService,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecReturnAttributes as String: kCFBooleanTrue as Any,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .failure(.notFound) }
        guard status == errSecSuccess, let items = result as? [[String: Any]], !items.isEmpty else {
            return .failure(.loadFailed)
        }

        let trimmedHint = accountHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matched: [String: Any]
        if !trimmedHint.isEmpty,
           let exact = items.first(where: { ($0[kSecAttrAccount as String] as? String) == trimmedHint }) {
            matched = exact
        } else {
            matched = items.max(by: { lhs, rhs in
                let leftDate = lhs[kSecAttrModificationDate as String] as? Date ?? .distantPast
                let rightDate = rhs[kSecAttrModificationDate as String] as? Date ?? .distantPast
                return leftDate < rightDate
            }) ?? items[0]
        }

        guard var data = matched[kSecValueData as String] as? Data, !data.isEmpty else {
            return .failure(.notFound)
        }
        defer { Self.zero(&data) }
        do {
            let secret = try data.withUnsafeBytes { try SecretBytes(copying: $0) }
            return .success(secret)
        } catch {
            return .failure(.loadFailed)
        }
    }

    public func hasBiometricUnlock(accountID: String) -> Bool {
        guard biometricKind.isAvailable, !accountID.isEmpty else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.biometricUnlockService,
            kSecAttrAccount as String: accountID,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecReturnAttributes as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return status == errSecSuccess
    }

    public func authenticateBiometrics(prompt: String) async -> Result<Void, SystemCredentialError> {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .failure(.notAvailable)
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: prompt)
            return ok ? .success(()) : .failure(.authenticationFailed)
        } catch let laError as LAError {
            return .failure(Self.mapLAError(laError))
        } catch {
            return .failure(.authenticationFailed)
        }
    }

    public func saveBiometricUnlockCode(_ code: SecretBytes, accountID: String) async -> Result<Void, SystemCredentialError> {
        defer { code.erase() }
        guard !accountID.isEmpty else { return .failure(.saveFailed) }

        var rawData: Data?
        do {
            rawData = try code.consume { buffer in Data(buffer) }
        } catch {
            return .failure(.saveFailed)
        }
        guard var secretData = rawData, !secretData.isEmpty else { return .failure(.saveFailed) }
        defer { Self.zero(&secretData) }

        var accessError: Unmanaged<CFError>?
        guard let accessControl = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            .biometryCurrentSet,
            &accessError
        ) else {
            return .failure(.notAvailable)
        }

        deleteBiometricUnlockCode(accountID: accountID)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.biometricUnlockService,
            kSecAttrAccount as String: accountID,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecAttrAccessControl as String: accessControl,
            kSecValueData as String: secretData,
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else { return .failure(.saveFailed) }
        return .success(())
    }

    public func loadBiometricUnlockCode(accountID: String, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        guard !accountID.isEmpty else { return .failure(.notFound) }
        let context = LAContext()
        context.localizedReason = prompt
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.biometricUnlockService,
            kSecAttrAccount as String: accountID,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseAuthenticationContext as String: context,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard var data = result as? Data, !data.isEmpty else { return .failure(.loadFailed) }
            defer { Self.zero(&data) }
            do {
                return .success(try data.withUnsafeBytes { try SecretBytes(copying: $0) })
            } catch {
                return .failure(.loadFailed)
            }
        case errSecUserCanceled, errSecAuthFailed:
            return .failure(status == errSecUserCanceled ? .cancelled : .authenticationFailed)
        case errSecItemNotFound:
            return .failure(.notFound)
        default:
            return .failure(.loadFailed)
        }
    }

    public func deleteBiometricUnlockCode(accountID: String) {
        guard !accountID.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.biometricUnlockService,
            kSecAttrAccount as String: accountID,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }

    private func evaluateOwnerIfAvailable(prompt: String) async -> Result<Void, SystemCredentialError> {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            do {
                let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: prompt)
                return ok ? .success(()) : .failure(.authenticationFailed)
            } catch let laError as LAError {
                return .failure(Self.mapLAError(laError))
            } catch {
                return .failure(.authenticationFailed)
            }
        }
        // On simulator or devices without a passcode set, Keychain items can still be stored/retrieved without blocking.
        if let laError = error as? LAError {
            if laError.code == .passcodeNotSet {
                return .success(())
            }
            return .failure(Self.mapLAError(laError))
        }
        return .failure(.authenticationFailed)
    }

    private static func mapLAError(_ error: LAError) -> SystemCredentialError {
        switch error.code {
        case .userCancel, .appCancel, .systemCancel, .userFallback:
            return .cancelled
        case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
            return .notAvailable
        default:
            return .authenticationFailed
        }
    }

    private static func zero(_ data: inout Data) {
        data.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
        }
        data.removeAll(keepingCapacity: false)
    }
}

/// Headless/test fallback that reports no biometric capability and refuses credential storage.
public struct UnavailableSystemCredentialStore: SystemCredentialStoring {
    public init() {}
    public var biometricKind: BiometricKind { .none }
    public func saveRecoveryPhrase(_ phrase: SecretBytes, accountName: String, prompt: String) async -> Result<Void, SystemCredentialError> {
        phrase.erase(); return .failure(.notAvailable)
    }
    public func loadRecoveryPhrase(accountHint: String?, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        .failure(.notAvailable)
    }
    public func hasBiometricUnlock(accountID: String) -> Bool { false }
    public func authenticateBiometrics(prompt: String) async -> Result<Void, SystemCredentialError> { .failure(.notAvailable) }
    public func saveBiometricUnlockCode(_ code: SecretBytes, accountID: String) async -> Result<Void, SystemCredentialError> {
        code.erase(); return .failure(.notAvailable)
    }
    public func loadBiometricUnlockCode(accountID: String, prompt: String) async -> Result<SecretBytes, SystemCredentialError> {
        .failure(.notAvailable)
    }
    public func deleteBiometricUnlockCode(accountID: String) {}
}
