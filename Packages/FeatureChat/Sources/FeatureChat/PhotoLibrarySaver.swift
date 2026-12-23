// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Foundation
import RFMedia
#if canImport(Photos) && os(iOS)
import Photos
#endif

/// Saves one photo or video to Photos with add-only access, after the shared permission flow granted it.
/// The app never asks for read access to the library.
enum PhotoLibrarySaver {
    static func save(_ url: URL, mime: String? = nil, fileName: String? = nil) async -> Bool {
        #if canImport(Photos) && os(iOS)
        guard PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized else { return false }
        let preparedVideo: VideoPlaybackFile? = try? VideoPlaybackFile.prepare(source: url, declaredMime: mime, declaredFileName: fileName)
        let isVideo = preparedVideo != nil
        let fileToSave = preparedVideo?.url ?? url
        defer { preparedVideo?.cleanup() }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                request.addResource(with: isVideo ? .video : .photo, fileURL: fileToSave, options: options)
            }, completionHandler: { success, _ in continuation.resume(returning: success) })
        }
        #else
        return false
        #endif
    }
}
