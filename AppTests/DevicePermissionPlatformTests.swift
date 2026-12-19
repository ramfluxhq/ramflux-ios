// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import XCTest
import UserNotifications
import AVFoundation
import Photos
@testable import AppData
@MainActor final class DevicePermissionPlatformTests: XCTestCase {
    func testStatusReadsNeverRegisterAndExplicitRegistrationChecksOSAuthority() async {
        var registrations = 0
        let repository = NativeDevicePermissionsRepository(defaults: .standard, registerNotification: { registrations += 1 })
        let before = await repository.snapshot()
        _ = await repository.snapshot()
        XCTAssertEqual(registrations, 0)
        await repository.registerForNotificationsIfAuthorized()
        await repository.registerForNotificationsIfAuthorized()
        let authorized = DevicePermission.notifications.isUsable(before[.notifications])
        XCTAssertEqual(registrations, authorized ? 1 : 0)
        _ = await repository.snapshot()
        XCTAssertEqual(registrations, authorized ? 1 : 0)
    }
    func testNativeAuthorizationEnumsKeepDeniedUndeterminedAndLimitedDistinct() {
        XCTAssertEqual(NativeDevicePermissionsRepository.notificationStatus(.notDetermined), .notAsked)
        XCTAssertEqual(NativeDevicePermissionsRepository.notificationStatus(.denied), .denied)
        XCTAssertEqual(NativeDevicePermissionsRepository.notificationStatus(.authorized), .allowed)
        XCTAssertEqual(NativeDevicePermissionsRepository.notificationStatus(.provisional), .limited)
        XCTAssertEqual(NativeDevicePermissionsRepository.notificationStatus(.ephemeral), .limited)
        XCTAssertEqual(NativeDevicePermissionsRepository.cameraStatus(.restricted), .restricted)
        XCTAssertEqual(NativeDevicePermissionsRepository.cameraStatus(.notDetermined), .notAsked)
        XCTAssertEqual(NativeDevicePermissionsRepository.cameraStatus(.denied), .denied)
        XCTAssertEqual(NativeDevicePermissionsRepository.cameraStatus(.authorized), .allowed)
        XCTAssertEqual(NativeDevicePermissionsRepository.photoStatus(.restricted), .restricted)
        XCTAssertEqual(NativeDevicePermissionsRepository.photoStatus(.limited), .limited)
        XCTAssertEqual(NativeDevicePermissionsRepository.photoStatus(.authorized), .allowed)
        XCTAssertEqual(NativeDevicePermissionsRepository.photoStatus(.denied), .denied)
        XCTAssertEqual(NativeDevicePermissionsRepository.photoStatus(.notDetermined), .notAsked)
    }
    func testBuiltAppContainsOnlyLocalizedMinimalUsageDescriptions() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(Set(info.keys.filter { $0.hasSuffix("UsageDescription") }), Set(["NSMicrophoneUsageDescription", "NSCameraUsageDescription", "NSPhotoLibraryAddUsageDescription", "NSFaceIDUsageDescription"]))
        XCTAssertEqual(info["UIBackgroundModes"] as? [String], ["remote-notification", "audio", "voip"])
        for (language, camera) in [("en", "Ramflux uses the camera only during 1:1 video calls, taking a photo, or scanning a QR code."), ("zh-CN", "Ramflux 仅在一对一视频通话、拍照或扫描二维码时使用相机。")] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let localized = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(localized.localizedString(forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"), camera)
            for key in ["NSMicrophoneUsageDescription", "NSPhotoLibraryAddUsageDescription", "NSFaceIDUsageDescription"] {
                XCTAssertNotEqual(localized.localizedString(forKey: key, value: nil, table: "InfoPlist"), key)
            }
        }
    }
    func testSnapshotReadsRealOSStatusesAndRefusesUnavailablePermission() async {
        let repository = NativeDevicePermissionsRepository()
        let snapshot = await repository.snapshot()
        let notificationSettings = await UNUserNotificationCenter.current().notificationSettings()
        let expectedMicrophone: DevicePermissionStatus = switch AVAudioApplication.shared.recordPermission {
        case .undetermined: .notAsked
        case .denied: .denied
        case .granted: .allowed
        @unknown default: .unavailable
        }
        XCTAssertEqual(snapshot[.notifications], NativeDevicePermissionsRepository.notificationStatus(notificationSettings.authorizationStatus))
        XCTAssertEqual(snapshot[.microphone], expectedMicrophone)
        XCTAssertEqual(snapshot[.camera], NativeDevicePermissionsRepository.cameraStatus(AVCaptureDevice.authorizationStatus(for: .video)))
        XCTAssertEqual(snapshot[.photoAdd], NativeDevicePermissionsRepository.photoStatus(PHPhotoLibrary.authorizationStatus(for: .addOnly)))
        XCTAssertEqual(snapshot[.photoPicker], .notRequired); XCTAssertEqual(snapshot[.files], .notRequired)
        XCTAssertEqual(snapshot[.incomingCalls], .unavailable)
        let result = await repository.request(.incomingCalls)
        guard case .failure(.unsupported) = result else { XCTFail("Unavailable permission must return unsupported without prompting"); return }
    }
}
