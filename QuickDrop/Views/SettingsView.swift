import SwiftUI
import SwiftData

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var network = NetworkMonitor.shared

    @State private var meInfo: MeResponse?
    @State private var isLoadingMe = false
    @State private var loadError: String?
    @State private var showLogoutConfirmation = false
    @State private var autoSync = UserDefaults.standard.bool(forKey: "auto_sync_enabled")
    @State private var wifiOnly = UserDefaults.standard.bool(forKey: "wifi_only")

    @Query private var syncRecords: [SyncRecord]

    var body: some View {
        NavigationStack {
            List {
                accountSection
                syncPreferencesSection
                networkSection
                storageSection
                dangerSection
            }
            .navigationTitle("Settings")
            .onAppear {
                loadAccountInfo()
            }
        }
    }

    // MARK: - Sections

    private var accountSection: some View {
        Section("Account") {
            LabeledContent("Email") {
                Text(appState.email)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Device") {
                Text(appState.deviceName)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Server") {
                Text(appState.serverURL?.host() ?? "\u{2014}")
                    .foregroundStyle(.secondary)
            }
            if let me = meInfo {
                LabeledContent("Upload Prefix") {
                    Text(me.uploadPrefix)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Server Files") {
                    Text("\(me.stats.totalFiles)")
                        .monospacedDigit()
                }
                LabeledContent("Server Storage") {
                    Text(formattedBytes(me.stats.totalBytes))
                        .monospacedDigit()
                }
                if let lastUpload = me.stats.lastUploadAt {
                    LabeledContent("Last Upload") {
                        Text(lastUpload, style: .relative)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if isLoadingMe {
                HStack {
                    ProgressView()
                    Text("Loading\u{2026}")
                        .foregroundStyle(.secondary)
                }
            } else if let loadError {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .onTapGesture {
                    self.loadError = nil
                    loadAccountInfo()
                }
            }
        }
    }

    private var syncPreferencesSection: some View {
        Section {
            Toggle("Auto Sync", isOn: $autoSync)
                .onChange(of: autoSync) { _, newValue in
                    UserDefaults.standard.set(newValue, forKey: "auto_sync_enabled")
                    if newValue {
                        BackgroundSync.shared.scheduleSyncIfNeeded()
                    }
                }
            Toggle("Wi-Fi Only", isOn: $wifiOnly)
                .onChange(of: wifiOnly) { _, newValue in
                    UserDefaults.standard.set(newValue, forKey: "wifi_only")
                }
        } header: {
            Text("Sync")
        } footer: {
            if wifiOnly {
                Text("Sync will only run when connected to Wi-Fi.")
            }
        }
    }

    @ViewBuilder
    private var networkSection: some View {
        Section("Network") {
            LabeledContent("Connection") {
                if !network.isConnected {
                    Label("Offline", systemImage: "wifi.slash")
                        .foregroundStyle(.red)
                } else if network.isOnWiFi {
                    Label("Wi-Fi", systemImage: "wifi")
                        .foregroundStyle(.green)
                } else {
                    Label("Cellular", systemImage: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(.orange)
                }
            }
            LabeledContent("Sync Allowed") {
                Image(systemName: network.isSyncAllowed ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(network.isSyncAllowed ? .green : .red)
            }
        }
    }

    private var storageSection: some View {
        Section("Local Database") {
            LabeledContent("Sync Records") {
                Text("\(syncRecords.count)")
                    .monospacedDigit()
            }
            LabeledContent("Verified") {
                Text("\(syncRecords.filter(\.verified).count)")
                    .monospacedDigit()
            }
            let totalBytes = syncRecords.reduce(0) { $0 + $1.fileSize }
            LabeledContent("Total Synced Size") {
                Text(formattedBytes(totalBytes))
                    .monospacedDigit()
            }
        }
    }

    private var dangerSection: some View {
        Section {
            Button("Sign Out", role: .destructive) {
                showLogoutConfirmation = true
            }
            .alert("Sign Out?", isPresented: $showLogoutConfirmation) {
                Button("Sign Out", role: .destructive) {
                    Task { await appState.logout() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will revoke the device token. You'll need to sign in again to sync.")
            }
        }
    }

    // MARK: - Actions

    private func loadAccountInfo() {
        guard meInfo == nil, loadError == nil else { return }
        isLoadingMe = true
        Task { @MainActor in
            do {
                meInfo = try await APIClient.shared.me()
            } catch {
                Log.warning("Failed to load account info: \(error)")
                loadError = error.localizedDescription
            }
            isLoadingMe = false
        }
    }

    private func formattedBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

#Preview {
    SettingsView()
        .environmentObject(AppState())
        .modelContainer(for: SyncRecord.self)
}
