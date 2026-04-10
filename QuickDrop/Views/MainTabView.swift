import SwiftUI

struct MainTabView: View {
    var body: some View {
        TabView {
            SyncStatusView()
                .tabItem {
                    Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                }

            CleanupView()
                .tabItem {
                    Label("Cleanup", systemImage: "trash")
                }

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gear")
                }
        }
    }
}

#Preview {
    MainTabView()
        .environmentObject(AppState())
}
