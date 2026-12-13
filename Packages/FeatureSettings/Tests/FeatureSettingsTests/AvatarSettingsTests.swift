// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import Synchronization
import Testing
import AppData
@testable import FeatureSettings

private final class StubAvatarRepository: AvatarRepository {
    let current = Mutex<OwnAvatarRecord>(OwnAvatarRecord(revision: .initial, hasAvatar: false))
    let failNextSetWithConflict = Mutex(false)
    let setRevisions = Mutex<[AvatarRevision?]>([])
    let removeRevisions = Mutex<[AvatarRevision]>([])

    func ownAvatar(account: String, includeBytes: Bool) async -> RepositoryResult<OwnAvatarRecord> {
        .success(current.withLock { $0 })
    }

    func setOwnAvatar(account: String, imageData: Data, expectedRevision: AvatarRevision?, operationID: String) async -> RepositoryResult<OwnAvatarRecord> {
        setRevisions.withLock { $0.append(expectedRevision) }
        let shouldConflict = failNextSetWithConflict.withLock { val -> Bool in
            let was = val; val = false; return was
        }
        if shouldConflict {
            current.withLock { $0 = OwnAvatarRecord(revision: AvatarRevision(writerEpoch: "1", seq: "5"), hasAvatar: true, pngData: Data([1, 2, 3])) }
            return .failure(.unavailableResource("avatar.error.conflict"))
        }
        let nextSeq = String((UInt64(expectedRevision?.seq ?? "0") ?? 0) + 1)
        let updated = OwnAvatarRecord(revision: AvatarRevision(writerEpoch: "1", seq: nextSeq), hasAvatar: true, pngData: imageData)
        current.withLock { $0 = updated }
        return .success(updated)
    }

    func removeOwnAvatar(account: String, expectedRevision: AvatarRevision, operationID: String) async -> RepositoryResult<OwnAvatarRecord> {
        removeRevisions.withLock { $0.append(expectedRevision) }
        let removed = OwnAvatarRecord(revision: AvatarRevision(writerEpoch: expectedRevision.writerEpoch, seq: String((UInt64(expectedRevision.seq) ?? 0) + 1)), hasAvatar: false)
        current.withLock { $0 = removed }
        return .success(removed)
    }

    func contactAvatar(account: String, contact: String, includeBytes: Bool) async -> RepositoryResult<ContactAvatarRecord> {
        .failure(.sdkUnavailable)
    }
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct AvatarSettingsTests {
    @Test func ownAvatarUploadConflictReloadRetryAndConfirmedRemove() async {
        let avatars = StubAvatarRepository()
        avatars.failNextSetWithConflict.withLock { $0 = true }
        let vm = SettingsViewModel(
            repository: UnavailableSettingsRepository(),
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(),
            avatars: avatars,
            account: "acc-1",
            state: SettingsState(route: .account),
            emit: { _ in }
        )

        vm.send(.appeared)
        await vm.settle()
        #expect(vm.state.ownAvatar?.hasAvatar == false)

        // Upload hits conflict -> reloads seq 5 and marks avatarConflict = true.
        let sample = Data([0x89, 0x50, 0x4E, 0x47])
        vm.send(.setAvatar(sample))
        await vm.settle()
        #expect(vm.state.avatarConflict == true)
        #expect(vm.state.ownAvatar?.revision == AvatarRevision(writerEpoch: "1", seq: "5"))

        // Retry uses reloaded revision (seq 5) and succeeds.
        vm.send(.retryAvatarConflict)
        await vm.settle()
        #expect(vm.state.avatarConflict == false)
        #expect(vm.state.avatarFailure == nil)
        #expect(vm.state.ownAvatar?.revision == AvatarRevision(writerEpoch: "1", seq: "6"))
        #expect(vm.state.ownAvatar?.hasAvatar == true)
        #expect(avatars.setRevisions.withLock { $0 } == [AvatarRevision.initial, AvatarRevision(writerEpoch: "1", seq: "5")])

        // Remove requires confirmation.
        vm.send(.requestRemoveAvatar)
        #expect(vm.state.confirmingRemoveAvatar == true)
        vm.send(.confirmRemoveAvatar)
        await vm.settle()
        #expect(vm.state.confirmingRemoveAvatar == false)
        #expect(vm.state.ownAvatar?.hasAvatar == false)
        #expect(avatars.removeRevisions.withLock { $0 } == [AvatarRevision(writerEpoch: "1", seq: "6")])
    }

    @Test func refreshAfterInitialLoadOrAvatarUploadNeverFlashesFullPageLoading() async {
        let avatars = StubAvatarRepository()
        let vm = SettingsViewModel(
            repository: UnavailableSettingsRepository(),
            nodes: UnavailableNodeRepository(),
            preferences: NativePreferencesRepository(),
            avatars: avatars,
            account: "acc-1",
            state: SettingsState(route: .account),
            emit: { _ in }
        )

        // Initial cold load sets loading=true until settled, then marks hasLoaded=true.
        vm.send(.appeared)
        #expect(vm.state.loading == true)
        await vm.settle()
        #expect(vm.state.loading == false)
        #expect(vm.state.hasLoaded == true)

        // Returning from PhotosPicker (scenePhase -> .active sends .refresh) must keep loading == false.
        vm.send(.refresh)
        #expect(vm.state.loading == false, "Background refresh after initial load must never set state.loading = true")
        #expect(vm.state.refreshing == true)
        await vm.settle()
        #expect(vm.state.loading == false)
        #expect(vm.state.refreshing == false)

        // Uploading avatar and refreshing again never sets state.loading = true.
        vm.send(.setAvatar(Data([0x89, 0x50, 0x4E, 0x47])))
        vm.send(.refresh)
        #expect(vm.state.loading == false)
        await vm.settle()
        #expect(vm.state.loading == false)
        #expect(vm.state.ownAvatar?.hasAvatar == true)
    }
}
