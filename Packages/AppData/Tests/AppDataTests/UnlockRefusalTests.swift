// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Testing
import RamfluxCore
@testable import AppData

private struct NoCancellation: CancellationHandle { func cancel() {} }
/// A core whose `account.unlock` (a secret request with a secret response) is refused the way the native core refuses it: the
/// reason code on the failure and the refusal frame sealed, with no plain response.
private final class SealedRefusalCore: CoreTransport {
    let attemptsLeft: JSONValue
    init(attemptsLeft: JSONValue) { self.attemptsLeft = attemptsLeft }
    func newCancellation() throws -> any CancellationHandle { NoCancellation() }
    func execute(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> JSONValue { throw BridgeError.invalidInput }
    func executeSecret(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> JSONValue { throw BridgeError.invalidInput }
    func executeSecretResponse(_ request: CoreRequest, cancellation: any CancellationHandle) throws -> SecretBytes { throw BridgeError.invalidInput }
    func executeSecretRequestResponse(_ request: SecretRequest, cancellation: any CancellationHandle) throws -> SecretBytes {
        guard request.request.method == "account.unlock" else { throw BridgeError.invalidInput }
        let error = JSONValue.object(["code": .string("AuthFailed"), "reason_code": .string("wrong_passphrase"), "code_attempts_before_exhausted": attemptsLeft])
        let frame = JSONValue.object(["code": .number(5), "response": .object(["ok": .bool(false), "error": error])])
        let bytes = try JSONEncoder().encode(frame)
        let sealed = try bytes.withUnsafeBytes { try SecretBytes(copying: $0) }
        throw CoreFailure(code: 5, effect: .none, reasonCode: "wrong_passphrase", sealedResponse: sealed)
    }
    func start() throws {}; func close() throws {}; func resume() throws {}; func resetEvents() throws {}
    func suspend() throws -> JSONValue { .object(["data_root_lock_released": .bool(true)]) }
    func subscribe(_ filter: SubscriptionFilter) throws -> any EventQueue { throw BridgeError.invalidInput }
}

/// A wrong account code on `account.unlock` reaches the lock page with the attempts left that core put in the sealed refusal.
@Suite(.timeLimit(.minutes(1))) struct UnlockRefusalTests {
    private let english = Locale(identifier: "en")
    private func unlock(attemptsLeft: JSONValue) async -> RepositoryResult<AccountRecord> {
        let repository = NativeOnboardingRepository(client: RamfluxClient(transport: SealedRefusalCore(attemptsLeft: attemptsLeft)))
        return await repository.unlock(accountID: "account-abcd1234efgh", submission: SensitiveSubmission(values: ["passphrase": "135790"], accountCode: .existing))
    }
    @Test func aSealedWrongCodeRefusalCarriesTheAttemptsLeft() async {
        let result = await unlock(attemptsLeft: .unsigned(3))
        #expect(result == .failure(.accountCodeWrong(attemptsLeft: 3)))
        guard case .failure(let failure) = result else { return }
        #expect(failure.message(locale: english) == "That account code is not right. 3 attempts left.")
    }
    @Test func aSealedWrongCodeRefusalWithNoAttemptsLeftShowsThePlainLine() async {
        let result = await unlock(attemptsLeft: .unsigned(0))
        #expect(result == .failure(.accountCode(.wrong)))
        guard case .failure(let failure) = result else { return }
        #expect(failure.message(locale: english) == "That account code is not right.")
    }
}
