import Foundation
import BackgroundTasks
import SwiftData

/// Registers and handles BGTaskScheduler tasks for periodic background photo sync.
final class BackgroundSync: @unchecked Sendable {
    static let shared = BackgroundSync()

    static let syncTaskID = "com.quickdrop.ios.sync"
    static let cleanupTaskID = "com.quickdrop.ios.cleanup"

    private init() {}

    func registerTasks() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.syncTaskID,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleSyncTask(processingTask)
        }

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.cleanupTaskID,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleCleanupTask(processingTask)
        }
    }

    func scheduleSyncIfNeeded() {
        guard AuthManager.shared.storedCredentials() != nil else { return }

        let request = BGProcessingTaskRequest(identifier: Self.syncTaskID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)

        do {
            try BGTaskScheduler.shared.submit(request)
            Log.info("Scheduled background sync")
        } catch {
            Log.warning("Failed to schedule background sync: \(error)")
        }
    }

    func scheduleCleanupIfNeeded() {
        guard AuthManager.shared.storedCredentials() != nil else { return }

        let request = BGProcessingTaskRequest(identifier: Self.cleanupTaskID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)

        do {
            try BGTaskScheduler.shared.submit(request)
            Log.info("Scheduled background cleanup")
        } catch {
            Log.warning("Failed to schedule background cleanup: \(error)")
        }
    }

    // MARK: - Task handlers

    private func handleSyncTask(_ task: BGProcessingTask) {
        scheduleSyncIfNeeded()

        let syncTask = Task { @MainActor in
            let schema = Schema([SyncRecord.self])
            let config = ModelConfiguration(isStoredInMemoryOnly: false)
            guard let container = try? ModelContainer(for: schema, configurations: [config]) else {
                task.setTaskCompleted(success: false)
                return
            }
            let context = container.mainContext
            await SyncEngine.shared.runFullSync(modelContext: context, isBackground: true)
            task.setTaskCompleted(success: true)
        }

        task.expirationHandler = {
            syncTask.cancel()
        }
    }

    private func handleCleanupTask(_ task: BGProcessingTask) {
        scheduleCleanupIfNeeded()

        let cleanupTask = Task { @MainActor in
            let schema = Schema([SyncRecord.self])
            let config = ModelConfiguration(isStoredInMemoryOnly: false)
            guard let container = try? ModelContainer(for: schema, configurations: [config]) else {
                task.setTaskCompleted(success: false)
                return
            }
            let context = container.mainContext
            let engine = SyncEngine.shared

            let candidates = engine.cleanupCandidates(modelContext: context)
            Log.info("Background cleanup: \(candidates.count) verified candidates")

            // Re-verify a sample of records to keep the verified flag accurate.
            let toVerify = Array(candidates.prefix(50))
            var reverified = 0
            for record in toVerify {
                do {
                    let response = try await APIClient.shared.verify(objectName: record.objectName)
                    if record.verified != response.exists {
                        record.verified = response.exists
                        reverified += 1
                    }
                } catch {
                    break
                }
            }
            if reverified > 0 {
                try? context.save()
                Log.info("Background cleanup: updated \(reverified) verification states")
            }

            task.setTaskCompleted(success: true)
        }

        task.expirationHandler = {
            cleanupTask.cancel()
        }
    }
}
