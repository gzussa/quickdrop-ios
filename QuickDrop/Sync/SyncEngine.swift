import Foundation
import Photos
import SwiftData
import CryptoKit

/// Orchestrates the photo/video sync: enumerate local assets, diff against
/// server-known objects, upload new ones, verify, and mark as synced.
@MainActor
final class SyncEngine: ObservableObject {
    static let shared = SyncEngine()

    @Published var isSyncing = false
    @Published var progress: SyncProgress = .idle

    /// Size threshold: files under this use multipart proxy; above use signed URL.
    private let proxyUploadMaxBytes = 10 * 1024 * 1024 // 10 MB

    private let api = APIClient.shared
    private let photoLib = PhotoLibrary.shared

    enum SyncProgress: Equatable {
        case idle
        case enumerating
        case uploading(current: Int, total: Int, filename: String)
        case verifying(current: Int, total: Int)
        case finished(uploaded: Int, skipped: Int, failed: Int)
        case error(String)
    }

    private init() {}

    // MARK: - Full sync

    func runFullSync(modelContext: ModelContext) async {
        guard !isSyncing else {
            Log.info("Sync already in progress, skipping")
            return
        }
        isSyncing = true
        progress = .enumerating
        defer {
            isSyncing = false
        }

        do {
            let hasAccess = await photoLib.requestAccess()
            guard hasAccess else {
                progress = .error("Photo library access denied")
                return
            }

            let localAssets = photoLib.allAssets()
            Log.info("Found \(localAssets.count) local assets")

            let syncedIDs = try fetchSyncedLocalIDs(modelContext: modelContext)
            Log.info("\(syncedIDs.count) already synced locally")

            let serverObjects = try await fetchAllServerObjects()
            Log.info("\(serverObjects.count) objects known on server")

            let toUpload = localAssets.filter { !syncedIDs.contains($0.localIdentifier) }
            Log.info("\(toUpload.count) assets to upload")

            if toUpload.isEmpty {
                progress = .finished(uploaded: 0, skipped: localAssets.count, failed: 0)
                return
            }

            var uploaded = 0
            var failed = 0

            for (index, asset) in toUpload.enumerated() {
                let resources = PHAssetResource.assetResources(for: asset)
                let filename = resources.first?.originalFilename ?? "unknown"
                progress = .uploading(
                    current: index + 1,
                    total: toUpload.count,
                    filename: filename
                )

                do {
                    try await uploadAndRecord(asset: asset, modelContext: modelContext)
                    uploaded += 1
                } catch {
                    Log.warning("Failed to upload \(filename): \(error)")
                    failed += 1
                }
            }

            try modelContext.save()
            progress = .finished(
                uploaded: uploaded,
                skipped: localAssets.count - toUpload.count,
                failed: failed
            )
            Log.info("Sync complete: \(uploaded) uploaded, \(failed) failed")
        } catch {
            Log.error("Sync failed: \(error)")
            progress = .error(error.localizedDescription)
        }
    }

    // MARK: - Cleanup candidates

    /// Returns assets that have been uploaded AND verified on the server.
    func cleanupCandidates(modelContext: ModelContext) -> [SyncRecord] {
        let descriptor = FetchDescriptor<SyncRecord>(
            predicate: #Predicate { $0.verified == true }
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Requests deletion of verified assets from the photo library.
    func deleteVerifiedAssets(records: [SyncRecord]) async -> Int {
        let identifiers = records.map(\.localIdentifier)
        let result = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        guard !assets.isEmpty else { return 0 }
        let ok = await photoLib.deleteAssets(assets)
        return ok ? assets.count : 0
    }

    // MARK: - Private

    private func fetchSyncedLocalIDs(modelContext: ModelContext) throws -> Set<String> {
        let descriptor = FetchDescriptor<SyncRecord>()
        let records = try modelContext.fetch(descriptor)
        return Set(records.map(\.localIdentifier))
    }

    private func fetchAllServerObjects() async throws -> Set<String> {
        var all = Set<String>()
        var cursor: String? = nil
        repeat {
            let response = try await api.synced(cursor: cursor, limit: 2000)
            all.formUnion(response.objects)
            cursor = response.nextCursor
        } while cursor != nil
        return all
    }

    private func uploadAndRecord(asset: PHAsset, modelContext: ModelContext) async throws {
        let exported = try await photoLib.exportOriginalData(for: asset)

        let hashDigest = SHA256.hash(data: exported.data)
        let sha256Hex = hashDigest.map { String(format: "%02x", $0) }.joined()

        let dateFolder = folderName(for: asset.creationDate)
        let relativePath = dateFolder

        let objectName: String

        if exported.data.count <= proxyUploadMaxBytes {
            let response = try await api.uploadViaProxy(
                fileData: exported.data,
                filename: exported.filename,
                contentType: exported.contentType,
                relativePath: relativePath
            )
            guard response.ok, let name = response.objectName else {
                throw SyncError.uploadFailed(response.error ?? "Unknown error")
            }
            objectName = name
        } else {
            let signedResponse = try await api.requestSignedURL(
                filename: exported.filename,
                contentType: exported.contentType,
                fileSize: exported.data.count,
                relativePath: relativePath
            )
            guard signedResponse.ok else {
                throw SyncError.signedURLFailed
            }
            let url = signedResponse.uploadURL ?? signedResponse.sessionURL
            guard let uploadURL = url else {
                throw SyncError.signedURLFailed
            }
            try await api.uploadViaSignedURL(
                uploadURL: uploadURL,
                fileData: exported.data,
                contentType: exported.contentType
            )
            objectName = signedResponse.objectName
        }

        let verifyResponse = try await api.verify(objectName: objectName)

        let record = SyncRecord(
            localIdentifier: asset.localIdentifier,
            objectName: objectName,
            filename: exported.filename,
            contentType: exported.contentType,
            fileSize: exported.data.count,
            creationDate: asset.creationDate,
            syncedAt: .now,
            verified: verifyResponse.exists,
            sha256: sha256Hex
        )
        modelContext.insert(record)
    }

    /// Groups uploads into YYYY/MM date folders based on creation date.
    private func folderName(for date: Date?) -> String {
        guard let date else { return "Unknown" }
        let cal = Calendar.current
        let year = cal.component(.year, from: date)
        let month = cal.component(.month, from: date)
        return String(format: "%04d/%02d", year, month)
    }
}

enum SyncError: LocalizedError {
    case uploadFailed(String)
    case signedURLFailed
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .uploadFailed(let msg): return "Upload failed: \(msg)"
        case .signedURLFailed: return "Could not obtain upload URL"
        case .verificationFailed: return "Server verification failed"
        }
    }
}
