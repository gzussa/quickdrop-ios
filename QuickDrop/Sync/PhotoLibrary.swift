import Foundation
import Photos
import UIKit
import UniformTypeIdentifiers

/// Wraps PhotoKit to enumerate assets and export their original data with metadata.
final class PhotoLibrary: @unchecked Sendable {
    static let shared = PhotoLibrary()

    private init() {}

    // MARK: - Authorization

    func requestAccess() async -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let newStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            return newStatus == .authorized || newStatus == .limited
        default:
            return false
        }
    }

    var currentAuthStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    // MARK: - Asset enumeration

    /// Returns all photo and video assets sorted by creation date (oldest first).
    func allAssets() -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.includeHiddenAssets = false
        let result = PHAsset.fetchAssets(with: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        return assets
    }

    /// Returns only assets created after a given date.
    func assetsSince(_ date: Date) -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate > %@", date as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        return assets
    }

    // MARK: - Export

    struct ExportedAsset {
        let data: Data
        let filename: String
        let uniformType: UTType
        let contentType: String

        /// Size in bytes (from the exported data).
        var fileSize: Int { data.count }
    }

    struct ExportedAssetFile {
        let fileURL: URL
        let fileSize: Int
        let filename: String
        let uniformType: UTType
        let contentType: String
    }

    /// Exports the original (full-quality, with metadata) data for an asset.
    /// Uses PHAssetResource to avoid re-encoding and preserve EXIF/metadata.
    func exportOriginalData(for asset: PHAsset) async throws -> ExportedAsset {
        let resources = PHAssetResource.assetResources(for: asset)

        let resource = selectPrimaryResource(asset: asset, resources: resources)
        guard let resource else {
            throw PhotoLibraryError.noResourceAvailable
        }

        let data = try await loadResourceData(resource)
        let filename = resource.originalFilename
        let uti = UTType(resource.uniformTypeIdentifier) ?? (asset.mediaType == .video ? .mpeg4Movie : .jpeg)
        let mime = uti.preferredMIMEType ?? "application/octet-stream"

        return ExportedAsset(
            data: data,
            filename: filename,
            uniformType: uti,
            contentType: mime
        )
    }

    /// Exports the original asset to a temporary file on disk.
    /// Preferred for large files to avoid holding the full buffer in memory.
    func exportToTempFile(for asset: PHAsset) async throws -> ExportedAssetFile {
        let resources = PHAssetResource.assetResources(for: asset)

        let resource = selectPrimaryResource(asset: asset, resources: resources)
        guard let resource else {
            throw PhotoLibraryError.noResourceAvailable
        }

        let filename = resource.originalFilename
        let tempDir = FileManager.default.temporaryDirectory
        let tempURL = tempDir.appendingPathComponent("qd-export-\(UUID().uuidString)-\(filename)")

        try await exportResourceToFile(resource, destination: tempURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let fileSize = (attrs[.size] as? Int) ?? 0

        let uti = UTType(resource.uniformTypeIdentifier) ?? (asset.mediaType == .video ? .mpeg4Movie : .jpeg)
        let mime = uti.preferredMIMEType ?? "application/octet-stream"

        return ExportedAssetFile(
            fileURL: tempURL,
            fileSize: fileSize,
            filename: filename,
            uniformType: uti,
            contentType: mime
        )
    }

    // MARK: - Private helpers

    private func selectPrimaryResource(asset: PHAsset, resources: [PHAssetResource]) -> PHAssetResource? {
        if asset.mediaType == .video {
            return resources.first(where: { $0.type == .video })
                ?? resources.first(where: { $0.type == .fullSizeVideo })
                ?? resources.first
        } else {
            return resources.first(where: { $0.type == .photo })
                ?? resources.first(where: { $0.type == .fullSizePhoto })
                ?? resources.first
        }
    }

    private func loadResourceData(_ resource: PHAssetResource) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            var buffer = Data()
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true

            PHAssetResourceManager.default().requestData(
                for: resource,
                options: options,
                dataReceivedHandler: { chunk in
                    buffer.append(chunk)
                },
                completionHandler: { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: buffer)
                    }
                }
            )
        }
    }

    private func exportResourceToFile(_ resource: PHAssetResource, destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true

            PHAssetResourceManager.default().writeData(
                for: resource,
                toFile: destination,
                options: options
            ) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - Deletion

    /// Requests the user to delete assets from the photo library.
    /// Returns true if the user approved and deletion succeeded.
    func deleteAssets(_ assets: [PHAsset]) async -> Bool {
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
            }
            return true
        } catch {
            Log.warning("Delete assets failed: \(error)")
            return false
        }
    }
}

enum PhotoLibraryError: LocalizedError {
    case noResourceAvailable
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .noResourceAvailable:
            return "No exportable resource found for this asset."
        case .accessDenied:
            return "Photo library access denied. Grant access in Settings."
        }
    }
}
