import Foundation
import Photos
import SwiftData
import CryptoKit
import UniformTypeIdentifiers

/// Orchestrates photo/video sync: enumerate local assets, diff against
/// server-known objects, upload new ones in parallel, verify, and mark as synced.
@MainActor
final class SyncEngine: ObservableObject {
    static let shared = SyncEngine()

    @Published var isSyncing = false
    @Published var isPaused = false
    @Published var progress: SyncProgress = .idle

    /// Size threshold: files at or under this use multipart proxy; above use signed URL + file streaming.
    private let proxyUploadMaxBytes = 10 * 1024 * 1024 // 10 MB
    /// Max concurrent uploads within a TaskGroup.
    private let maxConcurrentUploads = 4

    private let api = APIClient.shared
    private let photoLib = PhotoLibrary.shared

    private var currentSyncTask: Task<Void, Never>?

    enum SyncProgress: Equatable {
        case idle
        case enumerating
        case uploading(current: Int, total: Int, filename: String, bytesSent: Int64, bytesTotal: Int64)
        case verifying(current: Int, total: Int)
        case paused(current: Int, total: Int)
        case finished(uploaded: Int, skipped: Int, failed: Int)
        case error(String)
    }

    private init() {}

    // MARK: - Controls

    func pause() {
        guard isSyncing, !isPaused else { return }
        isPaused = true
        if case .uploading(let c, let t, _, _, _) = progress {
            progress = .paused(current: c, total: t)
        }
        Log.info("Sync paused")
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        Log.info("Sync resumed")
    }

    func cancel() {
        currentSyncTask?.cancel()
        currentSyncTask = nil
        isPaused = false
        isSyncing = false
        progress = .idle
        Log.info("Sync cancelled")
    }

    // MARK: - Full sync

    func runFullSync(modelContext: ModelContext, isBackground: Bool = false) async {
        guard !isSyncing else {
            Log.info("Sync already in progress, skipping")
            return
        }

        let network = NetworkMonitor.shared
        guard network.isSyncAllowed else {
            let reason = network.isWiFiOnly
                ? "Wi-Fi only mode is enabled and no Wi-Fi connection is available."
                : "No network connection."
            progress = .error(reason)
            if isBackground {
                NotificationManager.shared.notifySyncBlocked(reason: reason)
            }
            return
        }

        isSyncing = true
        isPaused = false
        progress = .enumerating

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isSyncing = false }

            do {
                try Task.checkCancellation()

                let hasAccess = await photoLib.requestAccess()
                guard hasAccess else {
                    progress = .error("Photo library access denied")
                    if isBackground {
                        NotificationManager.shared.notifySyncBlocked(reason: "Photo library access denied.")
                    }
                    return
                }

                let localAssets = photoLib.allAssets()
                Log.info("Found \(localAssets.count) local assets")

                let syncedIDs = try fetchSyncedLocalIDs(modelContext: modelContext)
                Log.info("\(syncedIDs.count) already synced locally")

                try Task.checkCancellation()

                let serverObjects = try await fetchAllServerObjects()
                Log.info("\(serverObjects.count) objects known on server")

                let syncedObjectNames = try fetchSyncedObjectNames(modelContext: modelContext)

                var toUpload: [PHAsset] = []
                var reconciledCount = 0
                for asset in localAssets {
                    if syncedIDs.contains(asset.localIdentifier) { continue }
                    if reconcileWithServer(asset: asset, serverObjects: serverObjects, existingNames: syncedObjectNames, modelContext: modelContext) {
                        reconciledCount += 1
                        continue
                    }
                    toUpload.append(asset)
                }
                if reconciledCount > 0 {
                    Log.info("Reconciled \(reconciledCount) assets already on server (skipping re-upload)")
                    try modelContext.save()
                }

                Log.info("\(toUpload.count) assets to upload")

                if toUpload.isEmpty {
                    progress = .finished(uploaded: 0, skipped: localAssets.count, failed: 0)
                    return
                }

                try Task.checkCancellation()

                let (uploaded, failed) = await uploadAssets(
                    toUpload,
                    modelContext: modelContext,
                    isBackground: isBackground
                )

                try modelContext.save()

                progress = .finished(
                    uploaded: uploaded,
                    skipped: localAssets.count - toUpload.count,
                    failed: failed
                )
                Log.info("Sync complete: \(uploaded) uploaded, \(failed) failed, \(reconciledCount) reconciled")

                if isBackground {
                    NotificationManager.shared.notifySyncCompleted(uploaded: uploaded, failed: failed)
                }
            } catch is CancellationError {
                Log.info("Sync was cancelled")
                progress = .idle
            } catch let error as APIError where error.localizedDescription.contains("Not authenticated") {
                Log.error("Sync auth failure: \(error)")
                progress = .error(error.localizedDescription)
                if isBackground {
                    NotificationManager.shared.notifySyncBlocked(reason: "Authentication expired. Please sign in again.")
                }
            } catch {
                Log.error("Sync failed: \(error)")
                progress = .error(error.localizedDescription)
                if isBackground && !Task.isCancelled {
                    NotificationManager.shared.notifySyncCompleted(uploaded: 0, failed: 1)
                }
            }
        }
        currentSyncTask = task
        await task.value
    }

    // MARK: - Parallel uploads via TaskGroup

    private func uploadAssets(
        _ assets: [PHAsset],
        modelContext: ModelContext,
        isBackground: Bool
    ) async -> (uploaded: Int, failed: Int) {
        let total = assets.count
        var uploaded = 0
        var failed = 0
        var completedCount = 0

        let batchSize = maxConcurrentUploads
        var index = 0

        while index < assets.count {
            if Task.isCancelled { break }

            while isPaused {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { break }
            }
            if Task.isCancelled { break }

            let batchEnd = min(index + batchSize, assets.count)
            let batch = Array(assets[index..<batchEnd])

            let results = await withTaskGroup(of: UploadResult.self, returning: [UploadResult].self) { group in
                for asset in batch {
                    group.addTask { @MainActor [weak self] in
                        guard let self else { return UploadResult(identifier: asset.localIdentifier, success: false) }
                        do {
                            try await self.uploadAndRecord(asset: asset, modelContext: modelContext)
                            return UploadResult(identifier: asset.localIdentifier, success: true)
                        } catch {
                            let resources = PHAssetResource.assetResources(for: asset)
                            let filename = resources.first?.originalFilename ?? "unknown"
                            Log.warning("Failed to upload \(filename): \(error)")
                            return UploadResult(identifier: asset.localIdentifier, success: false)
                        }
                    }
                }
                var results: [UploadResult] = []
                for await result in group {
                    results.append(result)
                }
                return results
            }

            for result in results {
                completedCount += 1
                if result.success {
                    uploaded += 1
                } else {
                    failed += 1
                }
            }

            let lastFilename: String = {
                if let last = batch.last {
                    return PHAssetResource.assetResources(for: last).first?.originalFilename ?? ""
                }
                return ""
            }()
            progress = .uploading(
                current: completedCount,
                total: total,
                filename: lastFilename,
                bytesSent: 0,
                bytesTotal: 0
            )

            index = batchEnd
        }

        return (uploaded, failed)
    }

    private struct UploadResult: Sendable {
        let identifier: String
        let success: Bool
    }

    // MARK: - Cleanup candidates

    func cleanupCandidates(modelContext: ModelContext) -> [SyncRecord] {
        let descriptor = FetchDescriptor<SyncRecord>(
            predicate: #Predicate { $0.verified == true }
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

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

    // MARK: - Private: data queries

    private func fetchSyncedLocalIDs(modelContext: ModelContext) throws -> Set<String> {
        let descriptor = FetchDescriptor<SyncRecord>()
        let records = try modelContext.fetch(descriptor)
        return Set(records.map(\.localIdentifier))
    }

    private func fetchSyncedObjectNames(modelContext: ModelContext) throws -> Set<String> {
        let descriptor = FetchDescriptor<SyncRecord>()
        let records = try modelContext.fetch(descriptor)
        return Set(records.map(\.objectName))
    }

    private func fetchAllServerObjects() async throws -> Set<String> {
        var all = Set<String>()
        var cursor: String? = nil
        repeat {
            try Task.checkCancellation()
            let response = try await api.synced(cursor: cursor, limit: 2000)
            all.formUnion(response.objects)
            cursor = response.nextCursor
        } while cursor != nil
        return all
    }

    // MARK: - Private: server reconciliation

    /// Checks if a local asset already exists on the server (e.g. after reinstall).
    /// If found, creates a SyncRecord without re-uploading.
    private func reconcileWithServer(
        asset: PHAsset,
        serverObjects: Set<String>,
        existingNames: Set<String>,
        modelContext: ModelContext
    ) -> Bool {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first else { return false }
        let filename = resource.originalFilename
        let dateFolder = folderName(for: asset.creationDate)

        for serverName in serverObjects {
            if existingNames.contains(serverName) { continue }
            if serverName.contains(dateFolder) && serverName.hasSuffix(filename) {
                let record = SyncRecord(
                    localIdentifier: asset.localIdentifier,
                    objectName: serverName,
                    filename: filename,
                    contentType: UTType(resource.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream",
                    fileSize: 0,
                    creationDate: asset.creationDate,
                    syncedAt: .now,
                    verified: true,
                    sha256: nil
                )
                modelContext.insert(record)
                return true
            }
        }
        return false
    }

    // MARK: - Private: upload + record

    private func uploadAndRecord(asset: PHAsset, modelContext: ModelContext) async throws {
        let network = NetworkMonitor.shared
        guard network.isSyncAllowed else {
            throw APIError.wifiRequired
        }

        try Task.checkCancellation()

        let dateFolder = folderName(for: asset.creationDate)
        let relativePath = dateFolder
        let objectName: String
        let filename: String
        let contentType: String
        let fileSize: Int
        var sha256Hex: String?

        // Estimate size from PHAssetResource to choose export strategy.
        let resources = PHAssetResource.assetResources(for: asset)
        let estimatedSize = resources.first.flatMap { res -> Int? in
            let val = res.value(forKey: "fileSize") as? Int
            return val
        } ?? 0

        let useLargeFileStrategy = estimatedSize > proxyUploadMaxBytes

        if useLargeFileStrategy {
            // Stream large files via temp file to avoid memory pressure.
            let exported = try await photoLib.exportToTempFile(for: asset)
            defer { try? FileManager.default.removeItem(at: exported.fileURL) }

            filename = exported.filename
            contentType = exported.contentType
            fileSize = exported.fileSize

            // Hash from file in chunks to avoid loading all into memory.
            sha256Hex = try hashFile(at: exported.fileURL)

            let signedResponse = try await api.withRetry {
                try await self.api.requestSignedURL(
                    filename: exported.filename,
                    contentType: exported.contentType,
                    fileSize: exported.fileSize,
                    relativePath: relativePath
                )
            }
            guard signedResponse.ok else {
                throw SyncError.signedURLFailed
            }
            let url = signedResponse.uploadURL ?? signedResponse.sessionURL
            guard let uploadURL = url else {
                throw SyncError.signedURLFailed
            }

            try await api.withRetry {
                try await self.api.uploadViaSignedURL(
                    uploadURL: uploadURL,
                    fileURL: exported.fileURL,
                    contentType: exported.contentType,
                    fileSize: exported.fileSize
                )
            }
            objectName = signedResponse.objectName
        } else {
            // Small files: in-memory export + proxy upload.
            let exported = try await photoLib.exportOriginalData(for: asset)
            filename = exported.filename
            contentType = exported.contentType
            fileSize = exported.data.count

            let hashDigest = SHA256.hash(data: exported.data)
            sha256Hex = hashDigest.map { String(format: "%02x", $0) }.joined()

            let response = try await api.withRetry {
                try await self.api.uploadViaProxy(
                    fileData: exported.data,
                    filename: exported.filename,
                    contentType: exported.contentType,
                    relativePath: relativePath
                )
            }
            guard response.ok, let name = response.objectName else {
                throw SyncError.uploadFailed(response.error ?? "Unknown error")
            }
            objectName = name
        }

        try Task.checkCancellation()

        let verifyResponse = try await api.verify(objectName: objectName)

        let record = SyncRecord(
            localIdentifier: asset.localIdentifier,
            objectName: objectName,
            filename: filename,
            contentType: contentType,
            fileSize: fileSize,
            creationDate: asset.creationDate,
            syncedAt: .now,
            verified: verifyResponse.exists,
            sha256: sha256Hex
        )
        modelContext.insert(record)
    }

    /// SHA-256 hash of a file on disk, read in chunks.
    private func hashFile(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1024 * 1024 // 1 MB
        while autoreleasepool(invoking: {
            let data = handle.readData(ofLength: chunkSize)
            guard !data.isEmpty else { return false }
            hasher.update(data: data)
            return true
        }) {}
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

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
