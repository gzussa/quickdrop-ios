import SwiftUI
import SwiftData

@main
struct QuickDropApp: App {
    @StateObject private var appState = AppState()

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([SyncRecord.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .modelContainer(sharedModelContainer)
                .onAppear {
                    BackgroundSync.shared.registerTasks()
                    NotificationManager.shared.requestPermissionIfNeeded()
                    restoreAutoSyncIfNeeded()
                }
        }
    }

    private func restoreAutoSyncIfNeeded() {
        guard UserDefaults.standard.bool(forKey: "auto_sync_enabled") else { return }
        guard AuthManager.shared.storedCredentials() != nil else { return }
        BackgroundSync.shared.scheduleSyncIfNeeded()
    }
}

struct RootView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Group {
            if appState.isAuthenticated {
                MainTabView()
            } else {
                LoginView()
            }
        }
        .animation(.easeInOut, value: appState.isAuthenticated)
    }
}
