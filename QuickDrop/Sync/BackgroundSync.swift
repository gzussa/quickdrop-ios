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
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60) // 15 minutes

        do {
            try BGTaskScheduler.shared.submit(request)
            Log.info("Scheduled background sync")
        } catch {
            Log.warning("Failed to schedule background sync: \(error)")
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
            await SyncEngine.shared.runFullSync(modelContext: context)
            task.setTaskCompleted(success: true)
        }

        task.expirationHandler = {
            syncTask.cancel()
        }
    }

    private func handleCleanupTask(_ task: BGProcessingTask) {
        task.setTaskCompleted(success: true)
    }
}
