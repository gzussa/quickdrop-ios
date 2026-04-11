import Foundation
import UserNotifications

/// Manages local push notifications for sync lifecycle events.
/// Only sends notifications when the app is backgrounded to avoid noise.
final class NotificationManager: @unchecked Sendable {
    static let shared = NotificationManager()

    private init() {}

    func requestPermissionIfNeeded() {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    /// Sent after a background sync completes with meaningful work.
    func notifySyncCompleted(uploaded: Int, failed: Int) {
        guard uploaded > 0 || failed > 0 else { return }

        let content = UNMutableNotificationContent()
        content.sound = .default

        if failed > 0 && uploaded == 0 {
            content.title = "Sync Issues"
            content.body = "\(failed) file\(failed == 1 ? "" : "s") failed to upload."
            content.categoryIdentifier = "SYNC_ERROR"
        } else if failed > 0 {
            content.title = "Sync Completed with Errors"
            content.body = "\(uploaded) file\(uploaded == 1 ? "" : "s") uploaded, \(failed) failed."
            content.categoryIdentifier = "SYNC_PARTIAL"
        } else {
            content.title = "Sync Complete"
            content.body = "\(uploaded) file\(uploaded == 1 ? "" : "s") uploaded successfully."
            content.categoryIdentifier = "SYNC_SUCCESS"
        }

        let request = UNNotificationRequest(
            identifier: "sync-complete-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Sent only for critical errors that block all sync (auth failure, server unreachable).
    func notifySyncBlocked(reason: String) {
        let content = UNMutableNotificationContent()
        content.title = "Sync Blocked"
        content.body = reason
        content.sound = .default
        content.categoryIdentifier = "SYNC_BLOCKED"

        let request = UNNotificationRequest(
            identifier: "sync-blocked",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
