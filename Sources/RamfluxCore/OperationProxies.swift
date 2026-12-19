// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
// Generated forwarding APIs; SDK payload schemas remain authoritative.
public protocol A2IProxy: SDKProxyProtocol {}
public extension A2IProxy {
    func a2iAcknowledge(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.a2iAcknowledge, context: context, body: body, secrets: secrets)
    }
    func a2iAppend(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.a2iAppend, context: context, body: body, secrets: secrets)
    }
    func a2iList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.a2iList, context: context, body: body)
    }
    func a2iListPending(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.a2iListPending, context: context, body: body)
    }
}
public protocol AccountProxy: SDKProxyProtocol {}
public extension AccountProxy {
    func accountAppLockConfigure(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountAppLockConfigure, context: context, body: body)
    }
    func accountAppLockLifecycle(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountAppLockLifecycle, context: context, body: body)
    }
    func accountAppLockLock(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountAppLockLock, context: context, body: body)
    }
    func accountAppLockState(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountAppLockState, context: context, body: body)
    }
    func accountBackupCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.accountBackupCancel, context: context, body: body, secrets: secrets)
    }
    func accountBackupCreate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.accountBackupCreate, context: context, body: body, secrets: secrets)
    }
    func accountBackupJobs(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.accountBackupJobs, context: context, body: body, secrets: secrets)
    }
    func accountConfigGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountConfigGet, context: context, body: body)
    }
    func accountConfigSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountConfigSet, context: context, body: body, secrets: secrets)
    }
    func accountCreate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountCreate, context: context, body: body, secrets: secrets)
    }
    func accountCreateBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountCreateBegin, context: context, body: body, secrets: secrets)
    }
    func accountCreateCancel(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountCreateCancel, context: context, body: body)
    }
    func accountCreateConfirm(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountCreateConfirm, context: context, body: body, secrets: secrets)
    }
    func accountCreateHiddenChallenge(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountCreateHiddenChallenge, context: context, body: body)
    }
    func accountCreateShowOnce(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountCreateShowOnce, context: context, body: body)
    }
    func accountCustodyBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountCustodyBegin, context: context, body: body, secrets: secrets)
    }
    func accountCustodyCancel(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountCustodyCancel, context: context, body: body)
    }
    func accountCustodyConfirm(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountCustodyConfirm, context: context, body: body, secrets: secrets)
    }
    func accountCustodyHiddenChallenge(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountCustodyHiddenChallenge, context: context, body: body)
    }
    func accountCustodyShowOnce(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountCustodyShowOnce, context: context, body: body)
    }
    func accountDelete(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountDelete, context: context, body: body, secrets: secrets)
    }
    func accountDeleteWithRecovery(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountDeleteWithRecovery, context: context, body: body, secrets: secrets)
    }
    func accountExportAgentCredentials(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountExportAgentCredentials, context: context, body: body, secrets: secrets)
    }
    func accountList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountList, context: context, body: body)
    }
    func accountLock(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountLock, context: context, body: body, secrets: secrets)
    }
    func accountPassphraseRotate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountPassphraseRotate, context: context, body: body, secrets: secrets)
    }
    func accountPresenceNote(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountPresenceNote, context: context, body: body)
    }
    func accountReachGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountReachGet, context: context, body: body)
    }
    func accountReachSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountReachSet, context: context, body: body, secrets: secrets)
    }
    func accountRecoverBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountRecoverBegin, context: context, body: body, secrets: secrets)
    }
    func accountRecoverCancel(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.accountRecoverCancel, context: context, body: body)
    }
    func accountRecoverConfirm(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountRecoverConfirm, context: context, body: body, secrets: secrets)
    }
    func accountRemoveLocal(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.accountRemoveLocal, context: context, body: body, secrets: secrets)
    }
    func accountRestoreInstall(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.accountRestoreInstall, context: context, body: body, secrets: secrets)
    }
    func accountRestoreVerify(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.accountRestoreVerify, context: context, body: body, secrets: secrets)
    }
    func accountSignOut(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountSignOut, context: context, body: body, secrets: secrets)
    }
    func accountStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.accountStatus, context: context, body: body)
    }
    func accountSwitch(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountSwitch, context: context, body: body, secrets: secrets)
    }
    func accountUnlock(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.accountUnlock, context: context, body: body, secrets: secrets)
    }
}
public protocol AgentProxy: SDKProxyProtocol {}
public extension AgentProxy {
    func agentAccessSet(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentAccessSet, context: context, body: body)
    }
    func agentApprovalDecide(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentApprovalDecide, context: context, body: body)
    }
    func agentApprovalList(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentApprovalList, context: context, body: body)
    }
    func agentApprovalPublish(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentApprovalPublish, context: context, body: body)
    }
    func agentCatalog(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentCatalog, context: context, body: body)
    }
    func agentCreate(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentCreate, context: context, body: body)
    }
    func agentCreationDecide(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentCreationDecide, context: context, body: body)
    }
    func agentDelete(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentDelete, context: context, body: body)
    }
    func agentGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentGet, context: context, body: body)
    }
    func agentGroupJoin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.agentGroupJoin, context: context, body: body, secrets: secrets)
    }
    func agentGroupLeave(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.agentGroupLeave, context: context, body: body, secrets: secrets)
    }
    func agentHostManage(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentHostManage, context: context, body: body)
    }
    func agentJobList(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentJobList, context: context, body: body)
    }
    func agentJobPause(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentJobPause, context: context, body: body)
    }
    func agentJobRemove(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentJobRemove, context: context, body: body)
    }
    func agentJobResume(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentJobResume, context: context, body: body)
    }
    func agentJobSession(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentJobSession, context: context, body: body)
    }
    func agentJobSessions(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentJobSessions, context: context, body: body)
    }
    func agentList(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentList, context: context, body: body)
    }
    func agentOperationGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentOperationGet, context: context, body: body)
    }
    func agentPause(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentPause, context: context, body: body)
    }
    func agentPersonaEdit(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentPersonaEdit, context: context, body: body)
    }
    func agentProgress(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentProgress, context: context, body: body)
    }
    func agentResume(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentResume, context: context, body: body)
    }
    func agentRetire(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentRetire, context: context, body: body)
    }
    func agentTurnStop(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentTurnStop, context: context, body: body)
    }
    func agentUpdate(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentUpdate, context: context, body: body)
    }
    func agentWatch(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.agentWatch, context: context, body: body)
    }
}
public protocol AttachmentProxy: SDKProxyProtocol {}
public extension AttachmentProxy {
    func attachmentEnable(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentEnable, context: context, body: body, secrets: secrets)
    }
    func attachmentImportBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentImportBegin, context: context, body: body, secrets: secrets)
    }
    func attachmentImportCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentImportCancel, context: context, body: body, secrets: secrets)
    }
    func attachmentImportExport(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentImportExport, context: context, body: body, secrets: secrets)
    }
    func attachmentImportFinish(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentImportFinish, context: context, body: body, secrets: secrets)
    }
    func attachmentImportRead(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentImportRead, context: context, body: body, secrets: secrets)
    }
    func attachmentImportStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.attachmentImportStatus, context: context, body: body)
    }
    func attachmentLimits(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.attachmentLimits, context: context, body: body)
    }
    func attachmentPrepareBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentPrepareBegin, context: context, body: body, secrets: secrets)
    }
    func attachmentPrepareCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentPrepareCancel, context: context, body: body, secrets: secrets)
    }
    func attachmentPrepareChunk(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentPrepareChunk, context: context, body: body, secrets: secrets)
    }
    func attachmentPrepareFinish(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentPrepareFinish, context: context, body: body, secrets: secrets)
    }
    func attachmentPrepareRenew(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentPrepareRenew, context: context, body: body, secrets: secrets)
    }
    func attachmentPrepareStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.attachmentPrepareStatus, context: context, body: body)
    }
    func attachmentRevoke(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.attachmentRevoke, context: context, body: body, secrets: secrets)
    }
    func attachmentTransferList(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.attachmentTransferList, context: context, body: body)
    }
    func attachmentTransferPause(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.attachmentTransferPause, context: context, body: body)
    }
    func attachmentTransferResume(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.attachmentTransferResume, context: context, body: body)
    }
}
public protocol BotProxy: SDKProxyProtocol {}
public extension BotProxy {
    func botInstall(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.botInstall, context: context, body: body, secrets: secrets)
    }
    func botList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.botList, context: context, body: body)
    }
    func botRevoke(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.botRevoke, context: context, body: body, secrets: secrets)
    }
    func botTrustAdd(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.botTrustAdd, context: context, body: body, secrets: secrets)
    }
}
public protocol BusProxy: SDKProxyProtocol {}
public extension BusProxy {
    func busSubscribe(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.busSubscribe, context: context, body: body)
    }
}
public protocol CallProxy: SDKProxyProtocol {}
public extension CallProxy {
    func callAnswer(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callAnswer, context: context, body: body, secrets: secrets)
    }
    func callHangup(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callHangup, context: context, body: body, secrets: secrets)
    }
    func callInvite(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callInvite, context: context, body: body, secrets: secrets)
    }
    func callList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.callList, context: context, body: body)
    }
    func callMediaAudioActive(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callMediaAudioActive, context: context, body: body, secrets: secrets)
    }
    func callMediaAudioRoute(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callMediaAudioRoute, context: context, body: body, secrets: secrets)
    }
    func callMediaClose(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callMediaClose, context: context, body: body, secrets: secrets)
    }
    func callMediaOpen(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callMediaOpen, context: context, body: body, secrets: secrets)
    }
    func callMediaSetMuted(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callMediaSetMuted, context: context, body: body, secrets: secrets)
    }
    func callMediaSetVideo(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callMediaSetVideo, context: context, body: body, secrets: secrets)
    }
    func callMediaStatus(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callMediaStatus, context: context, body: body, secrets: secrets)
    }
    func callReject(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callReject, context: context, body: body, secrets: secrets)
    }
    func callSettingsGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.callSettingsGet, context: context, body: body)
    }
    func callSettingsSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callSettingsSet, context: context, body: body, secrets: secrets)
    }
    func callTransportClose(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.callTransportClose, context: context, body: body, secrets: secrets)
    }
    func callTransportPushFrame(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callTransportPushFrame, context: context, body: body, secrets: secrets)
    }
    func callTransportPushPcm(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.callTransportPushPcm, context: context, body: body, secrets: secrets)
    }
    func callTransportStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.callTransportStatus, context: context, body: body)
    }
    func callTransportTakePcm(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.callTransportTakePcm, context: context, body: body)
    }
    func callTransportVideoStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.callTransportVideoStatus, context: context, body: body)
    }
    func callTransportVideoSubmit(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.callTransportVideoSubmit, context: context, body: body, secrets: secrets)
    }
    func callTransportVideoTake(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.callTransportVideoTake, context: context, body: body)
    }
}
public protocol CardProxy: SDKProxyProtocol {}
public extension CardProxy {
    func cardSessionDispose(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.cardSessionDispose, context: context, body: body)
    }
    func cardSessionEvent(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.cardSessionEvent, context: context, body: body, secrets: secrets)
    }
    func cardSessionOpen(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.cardSessionOpen, context: context, body: body)
    }
    func cardSessionPresent(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.cardSessionPresent, context: context, body: body)
    }
    func cardSessionResume(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.cardSessionResume, context: context, body: body)
    }
    func cardSessionSlot(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.cardSessionSlot, context: context, body: body, secrets: secrets)
    }
    func cardSessionSubmit(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.cardSessionSubmit, context: context, body: body, secrets: secrets)
    }
    func cardSessionSuspend(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.cardSessionSuspend, context: context, body: body)
    }
    func cardSessionUpdate(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.cardSessionUpdate, context: context, body: body)
    }
}
public protocol ContactProxy: SDKProxyProtocol {}
public extension ContactProxy {
    func contactAccept(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactAccept, context: context, body: body, secrets: secrets)
    }
    func contactAdd(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactAdd, context: context, body: body, secrets: secrets)
    }
    func contactAvatarGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.contactAvatarGet, context: context, body: body)
    }
    func contactBlock(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactBlock, context: context, body: body, secrets: secrets)
    }
    func contactCardExport(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactCardExport, context: context, body: body, secrets: secrets)
    }
    func contactCardImport(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactCardImport, context: context, body: body, secrets: secrets)
    }
    func contactDecline(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactDecline, context: context, body: body, secrets: secrets)
    }
    func contactList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.contactList, context: context, body: body)
    }
    func contactReject(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactReject, context: context, body: body, secrets: secrets)
    }
    func contactRejected(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.contactRejected, context: context, body: body)
    }
    func contactRemove(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactRemove, context: context, body: body, secrets: secrets)
    }
    func contactRequest(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactRequest, context: context, body: body, secrets: secrets)
    }
    func contactRequestsDecline(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactRequestsDecline, context: context, body: body, secrets: secrets)
    }
    func contactRequestsList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.contactRequestsList, context: context, body: body)
    }
    func contactRequestsPolicyGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.contactRequestsPolicyGet, context: context, body: body)
    }
    func contactRequestsPolicySet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactRequestsPolicySet, context: context, body: body, secrets: secrets)
    }
    func contactRequestsReply(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactRequestsReply, context: context, body: body, secrets: secrets)
    }
    func contactSafetyNumber(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactSafetyNumber, context: context, body: body, secrets: secrets)
    }
    func contactTrustAcceptChange(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactTrustAcceptChange, context: context, body: body, secrets: secrets)
    }
    func contactUnblock(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactUnblock, context: context, body: body, secrets: secrets)
    }
    func contactVerificationStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.contactVerificationStatus, context: context, body: body)
    }
    func contactVerify(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.contactVerify, context: context, body: body, secrets: secrets)
    }
}
public protocol ConversationProxy: SDKProxyProtocol {}
public extension ConversationProxy {
    func conversationDelete(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationDelete, context: context, body: body, secrets: secrets)
    }
    func conversationDirectory(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.conversationDirectory, context: context, body: body)
    }
    func conversationDisappearingExpire(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationDisappearingExpire, context: context, body: body, secrets: secrets)
    }
    func conversationDisappearingSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationDisappearingSet, context: context, body: body, secrets: secrets)
    }
    func conversationDmId(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.conversationDmId, context: context, body: body)
    }
    func conversationEdit(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationEdit, context: context, body: body, secrets: secrets)
    }
    func conversationList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.conversationList, context: context, body: body)
    }
    func conversationMute(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationMute, context: context, body: body, secrets: secrets)
    }
    func conversationReact(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationReact, context: context, body: body, secrets: secrets)
    }
    func conversationReply(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationReply, context: context, body: body, secrets: secrets)
    }
    func conversationSecurity(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.conversationSecurity, context: context, body: body)
    }
    func conversationSend(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationSend, context: context, body: body, secrets: secrets)
    }
    func conversationSendPending(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.conversationSendPending, context: context, body: body)
    }
    func conversationSendStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.conversationSendStatus, context: context, body: body)
    }
    func conversationStart(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.conversationStart, context: context, body: body, secrets: secrets)
    }
}
public protocol DaemonProxy: SDKProxyProtocol {}
public extension DaemonProxy {
    func daemonStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.daemonStatus, context: context, body: body)
    }
}
public protocol DeviceProxy: SDKProxyProtocol {}
public extension DeviceProxy {
    func deviceActivityReport(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceActivityReport, context: context, body: body, secrets: secrets)
    }
    func deviceList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.deviceList, context: context, body: body)
    }
    func deviceNotificationsCleared(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceNotificationsCleared, context: context, body: body, secrets: secrets)
    }
    func devicePairApprove(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairApprove, context: context, body: body, secrets: secrets)
    }
    func devicePairBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairBegin, context: context, body: body, secrets: secrets)
    }
    func devicePairCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairCancel, context: context, body: body, secrets: secrets)
    }
    func devicePairCompare(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.devicePairCompare, context: context, body: body)
    }
    func devicePairConfirm(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairConfirm, context: context, body: body, secrets: secrets)
    }
    func devicePairJoin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairJoin, context: context, body: body, secrets: secrets)
    }
    func devicePairJoinQr(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairJoinQr, context: context, body: body, secrets: secrets)
    }
    func devicePairJoinQrAccept(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairJoinQrAccept, context: context, body: body, secrets: secrets)
    }
    func devicePairJoinQrCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePairJoinQrCancel, context: context, body: body, secrets: secrets)
    }
    func devicePairJoinQrStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.devicePairJoinQrStatus, context: context, body: body)
    }
    func devicePairStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.devicePairStatus, context: context, body: body)
    }
    func devicePushPolicySet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePushPolicySet, context: context, body: body, secrets: secrets)
    }
    func devicePushRouteSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePushRouteSet, context: context, body: body, secrets: secrets)
    }
    func devicePushRouteTest(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.devicePushRouteTest, context: context, body: body, secrets: secrets)
    }
    func deviceRefresh(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceRefresh, context: context, body: body, secrets: secrets)
    }
    func deviceRename(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceRename, context: context, body: body, secrets: secrets)
    }
    func deviceRevoke(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceRevoke, context: context, body: body, secrets: secrets)
    }
    func deviceSyncExport(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceSyncExport, context: context, body: body, secrets: secrets)
    }
    func deviceTransferAffirm(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceTransferAffirm, context: context, body: body, secrets: secrets)
    }
    func deviceTransferBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceTransferBegin, context: context, body: body, secrets: secrets)
    }
    func deviceTransferCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceTransferCancel, context: context, body: body, secrets: secrets)
    }
    func deviceTransferConfirm(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceTransferConfirm, context: context, body: body, secrets: secrets)
    }
    func deviceTransferJoin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceTransferJoin, context: context, body: body, secrets: secrets)
    }
    func deviceTransferPrepare(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceTransferPrepare, context: context, body: body, secrets: secrets)
    }
    func deviceTransferStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.deviceTransferStatus, context: context, body: body)
    }
    func deviceTransferTailAbandon(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceTransferTailAbandon, context: context, body: body, secrets: secrets)
    }
    func deviceUnlinkSelf(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.deviceUnlinkSelf, context: context, body: body, secrets: secrets)
    }
}
public protocol DiagProxy: SDKProxyProtocol {}
public extension DiagProxy {
    func diagExport(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.diagExport, context: context, body: body, secrets: secrets)
    }
    func diagResidue(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.diagResidue, context: context, body: body, secrets: secrets)
    }
    func diagSnapshot(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.diagSnapshot, context: context, body: body, secrets: secrets)
    }
}
public protocol GrantProxy: SDKProxyProtocol {}
public extension GrantProxy {
    func grantApprove(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.grantApprove, context: context, body: body, secrets: secrets)
    }
    func grantCreateStandingApproval(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.grantCreateStandingApproval, context: context, body: body, secrets: secrets)
    }
    func grantDeny(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.grantDeny, context: context, body: body, secrets: secrets)
    }
    func grantList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.grantList, context: context, body: body)
    }
    func grantListStandingApprovals(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.grantListStandingApprovals, context: context, body: body)
    }
    func grantRequest(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.grantRequest, context: context, body: body, secrets: secrets)
    }
    func grantRevoke(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.grantRevoke, context: context, body: body, secrets: secrets)
    }
    func grantRevokeStandingApproval(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.grantRevokeStandingApproval, context: context, body: body, secrets: secrets)
    }
}
public protocol GroupProxy: SDKProxyProtocol {}
public extension GroupProxy {
    func groupAvatarClear(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupAvatarClear, context: context, body: body, secrets: secrets)
    }
    func groupAvatarGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupAvatarGet, context: context, body: body)
    }
    func groupAvatarSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupAvatarSet, context: context, body: body, secrets: secrets)
    }
    func groupBansList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupBansList, context: context, body: body)
    }
    func groupCatchUp(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupCatchUp, context: context, body: body, secrets: secrets)
    }
    func groupCreate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupCreate, context: context, body: body, secrets: secrets)
    }
    func groupDissolve(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupDissolve, context: context, body: body, secrets: secrets)
    }
    func groupHistory(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupHistory, context: context, body: body)
    }
    func groupInfo(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupInfo, context: context, body: body)
    }
    func groupInviteCreate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupInviteCreate, context: context, body: body, secrets: secrets)
    }
    func groupInviteList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupInviteList, context: context, body: body)
    }
    func groupInviteRevoke(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupInviteRevoke, context: context, body: body, secrets: secrets)
    }
    func groupJoin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupJoin, context: context, body: body, secrets: secrets)
    }
    func groupJoinCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupJoinCancel, context: context, body: body, secrets: secrets)
    }
    func groupJoinPending(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupJoinPending, context: context, body: body)
    }
    func groupLeave(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupLeave, context: context, body: body, secrets: secrets)
    }
    func groupList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupList, context: context, body: body)
    }
    func groupMarkRead(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupMarkRead, context: context, body: body, secrets: secrets)
    }
    func groupMemberBan(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupMemberBan, context: context, body: body, secrets: secrets)
    }
    func groupMemberRemove(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupMemberRemove, context: context, body: body, secrets: secrets)
    }
    func groupMemberUnban(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupMemberUnban, context: context, body: body, secrets: secrets)
    }
    func groupMembers(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupMembers, context: context, body: body)
    }
    func groupMessageDelete(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupMessageDelete, context: context, body: body, secrets: secrets)
    }
    func groupMessageEdit(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupMessageEdit, context: context, body: body, secrets: secrets)
    }
    func groupMessageReact(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupMessageReact, context: context, body: body, secrets: secrets)
    }
    func groupOwnerTransfer(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupOwnerTransfer, context: context, body: body, secrets: secrets)
    }
    func groupRefresh(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupRefresh, context: context, body: body)
    }
    func groupRequestsApprove(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupRequestsApprove, context: context, body: body, secrets: secrets)
    }
    func groupRequestsDecline(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupRequestsDecline, context: context, body: body, secrets: secrets)
    }
    func groupRequestsList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.groupRequestsList, context: context, body: body)
    }
    func groupRoleSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupRoleSet, context: context, body: body, secrets: secrets)
    }
    func groupSend(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupSend, context: context, body: body, secrets: secrets)
    }
    func groupSettingsSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupSettingsSet, context: context, body: body, secrets: secrets)
    }
    func groupVoid(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.groupVoid, context: context, body: body, secrets: secrets)
    }
}
public protocol IdentityProxy: SDKProxyProtocol {}
public extension IdentityProxy {
    func identityDirectory(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.identityDirectory, context: context, body: body)
    }
}
public protocol MCPProxy: SDKProxyProtocol {}
public extension MCPProxy {
    func mcpApprovalDenied(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.mcpApprovalDenied, context: context, body: body, secrets: secrets)
    }
    func mcpApprovalGranted(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.mcpApprovalGranted, context: context, body: body, secrets: secrets)
    }
    func mcpApprovalList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.mcpApprovalList, context: context, body: body)
    }
    func mcpAuditList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.mcpAuditList, context: context, body: body)
    }
    func mcpServerAdd(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.mcpServerAdd, context: context, body: body, secrets: secrets)
    }
    func mcpServerList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.mcpServerList, context: context, body: body)
    }
    func mcpServerRefresh(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.mcpServerRefresh, context: context, body: body)
    }
    func mcpToolList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.mcpToolList, context: context, body: body)
    }
    func mcpToolStarted(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.mcpToolStarted, context: context, body: body, secrets: secrets)
    }
}
public protocol MessageProxy: SDKProxyProtocol {}
public extension MessageProxy {
    func messageAck(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.messageAck, context: context, body: body, secrets: secrets)
    }
    func messageDelete(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.messageDelete, context: context, body: body, secrets: secrets)
    }
    func messageFocus(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.messageFocus, context: context, body: body, secrets: secrets)
    }
    func messageFrankingEvidence(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.messageFrankingEvidence, context: context, body: body)
    }
    func messageRead(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.messageRead, context: context, body: body)
    }
    func messageReceiptDelivered(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.messageReceiptDelivered, context: context, body: body, secrets: secrets)
    }
    func messageReceiptRead(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.messageReceiptRead, context: context, body: body, secrets: secrets)
    }
    func messageReceive(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.messageReceive, context: context, body: body, secrets: secrets)
    }
    func messageSubmit(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.messageSubmit, context: context, body: body, secrets: secrets)
    }
}
public protocol NetworkProxy: SDKProxyProtocol {}
public extension NetworkProxy {
    func networkChanged(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.networkChanged, context: context, body: body)
    }
}
public protocol NodeProxy: SDKProxyProtocol {}
public extension NodeProxy {
    func nodeAdd(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.nodeAdd, context: context, body: body)
    }
    func nodeConfirm(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.nodeConfirm, context: context, body: body)
    }
    func nodeList(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.nodeList, context: context, body: body)
    }
    func nodeProbe(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.nodeProbe, context: context, body: body)
    }
    func nodeRemove(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.nodeRemove, context: context, body: body)
    }
    func nodeSetDefault(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.nodeSetDefault, context: context, body: body)
    }
    func nodeSetEnabled(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.nodeSetEnabled, context: context, body: body)
    }
}
public protocol NotificationProxy: SDKProxyProtocol {}
public extension NotificationProxy {
    func notificationItems(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.notificationItems, context: context, body: body)
    }
}
public protocol ObjectProxy: SDKProxyProtocol {}
public extension ObjectProxy {
    func objectDelete(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectDelete, context: context, body: body, secrets: secrets)
    }
    func objectDirectory(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.objectDirectory, context: context, body: body)
    }
    func objectFetch(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectFetch, context: context, body: body, secrets: secrets)
    }
    func objectGet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectGet, context: context, body: body, secrets: secrets)
    }
    func objectGetBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectGetBegin, context: context, body: body, secrets: secrets)
    }
    func objectGetFinish(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectGetFinish, context: context, body: body, secrets: secrets)
    }
    func objectGetRead(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectGetRead, context: context, body: body, secrets: secrets)
    }
    func objectGetStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.objectGetStatus, context: context, body: body)
    }
    func objectImport(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectImport, context: context, body: body, secrets: secrets)
    }
    func objectList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.objectList, context: context, body: body)
    }
    func objectPut(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectPut, context: context, body: body, secrets: secrets)
    }
    func objectPutBegin(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectPutBegin, context: context, body: body, secrets: secrets)
    }
    func objectPutChunk(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectPutChunk, context: context, body: body, secrets: secrets)
    }
    func objectPutFinish(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectPutFinish, context: context, body: body, secrets: secrets)
    }
    func objectPutStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.objectPutStatus, context: context, body: body)
    }
    func objectRevoke(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectRevoke, context: context, body: body, secrets: secrets)
    }
    func objectShare(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectShare, context: context, body: body, secrets: secrets)
    }
    func objectTransferResume(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.objectTransferResume, context: context, body: body, secrets: secrets)
    }
    func objectTransferStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.objectTransferStatus, context: context, body: body)
    }
}
public protocol ProfileProxy: SDKProxyProtocol {}
public extension ProfileProxy {
    func profileAvatarGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.profileAvatarGet, context: context, body: body)
    }
    func profileAvatarRemove(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.profileAvatarRemove, context: context, body: body)
    }
    func profileAvatarSet(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> JSONValue {
        try await performSecret(.profileAvatarSet, context: context, body: body, secrets: secrets)
    }
    func profileUpdate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.profileUpdate, context: context, body: body, secrets: secrets)
    }
}
public protocol PushProxy: SDKProxyProtocol {}
public extension PushProxy {
    func pushKeysetGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.pushKeysetGet, context: context, body: body)
    }
}
public protocol StreamProxy: SDKProxyProtocol {}
public extension StreamProxy {
    func streamRead(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.streamRead, context: context, body: body)
    }
}
public protocol SubscriptionProxy: SDKProxyProtocol {}
public extension SubscriptionProxy {
    func subscriptionClose(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.subscriptionClose, context: context, body: body)
    }
    func subscriptionOpen(context: RequestContext, body: JSONValue = .object([:])) async throws -> JSONValue {
        try await perform(.subscriptionOpen, context: context, body: body)
    }
}
public protocol SurfaceProxy: SDKProxyProtocol {}
public extension SurfaceProxy {
    func surfaceAction(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.surfaceAction, context: context, body: body, secrets: secrets)
    }
    func surfaceGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.surfaceGet, context: context, body: body)
    }
    func surfaceList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.surfaceList, context: context, body: body)
    }
    func surfaceRequestResync(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.surfaceRequestResync, context: context, body: body, secrets: secrets)
    }
    func surfaceResync(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.surfaceResync, context: context, body: body, secrets: secrets)
    }
    func surfaceSend(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.surfaceSend, context: context, body: body, secrets: secrets)
    }
}
public protocol SyncProxy: SDKProxyProtocol {}
public extension SyncProxy {
    func syncStatusGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.syncStatusGet, context: context, body: body)
    }
}
public protocol TaskProxy: SDKProxyProtocol {}
public extension TaskProxy {
    func taskAccept(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskAccept, context: context, body: body, secrets: secrets)
    }
    func taskCancel(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskCancel, context: context, body: body, secrets: secrets)
    }
    func taskDecisionProve(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskDecisionProve, context: context, body: body, secrets: secrets)
    }
    func taskDecline(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskDecline, context: context, body: body, secrets: secrets)
    }
    func taskGet(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.taskGet, context: context, body: body)
    }
    func taskList(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.taskList, context: context, body: body)
    }
    func taskPropose(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskPropose, context: context, body: body, secrets: secrets)
    }
    func taskResolve(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskResolve, context: context, body: body, secrets: secrets)
    }
    func taskStart(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskStart, context: context, body: body, secrets: secrets)
    }
    func taskUpdate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.taskUpdate, context: context, body: body, secrets: secrets)
    }
}
public protocol UsernameProxy: SDKProxyProtocol {}
public extension UsernameProxy {
    func usernameContactAdd(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.usernameContactAdd, context: context, body: body, secrets: secrets)
    }
    func usernameMutate(context: RequestContext, body: JSONValue = .object([:]), secrets: [String: SecretField] = [:]) async throws -> SecretBytes {
        try await performSecretRequestResponse(.usernameMutate, context: context, body: body, secrets: secrets)
    }
    func usernameResolve(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.usernameResolve, context: context, body: body)
    }
    func usernameStatus(context: RequestContext, body: JSONValue = .object([:])) async throws -> SecretBytes {
        try await performSecretResponse(.usernameStatus, context: context, body: body)
    }
}
