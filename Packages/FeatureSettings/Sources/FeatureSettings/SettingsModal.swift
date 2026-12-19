// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import SwiftUI
import UniformTypeIdentifiers
import AppData
import RFDesign
enum SettingsModal: Identifiable {
    case revoke(DeviceRecord), changeCode, removeLocal(String), signOut, claimUsername, appLockCode, recoverNetworking, deleteAccount(String), unlinkSelf(String)
    var id: String { switch self { case .revoke(let device): "revoke:" + device.id; case .changeCode: "changeCode"; case .removeLocal(let account): "removeLocal:" + account; case .signOut: "signOut"; case .claimUsername: "claimUsername"; case .appLockCode: "appLockCode"; case .recoverNetworking: "recoverNetworking"; case .deleteAccount(let account): "deleteAccount:" + account; case .unlinkSelf(let account): "unlinkSelf:" + account } }
}
