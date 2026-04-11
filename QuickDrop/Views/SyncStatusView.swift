import SwiftUI
import SwiftData
import Photos

@MainActor
struct SyncStatusView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var engine = SyncEngine.shared
    @ObservedObject private var network = NetworkMonitor.shared
    @Environment(\.modelContext) private var modelContext

    @Query private var syncRecords: [SyncRecord]
    @State private var photoCount: Int = 0
    @State private var photoAccess: PHAuthorizationStatus = .notDetermined

    var body: some View {
        NavigationStack {
            List {
                networkWarningSection
                statusSection
                statsSection
                controlsSection
            }
            .navigationTitle("Sync")
            .refreshable {
                await startSync()
            }
            .onAppear {
                updatePhotoCount()
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var networkWarningSection: some View {
        if !network.isConnected {
            Section {
                Label("No network connection", systemImage: "wifi.slash")
                    .foregroundStyle(.red)
            }
        } else if network.isWiFiOnly && !network.isOnWiFi {
            Section {
                Label("Waiting for Wi-Fi (Wi-Fi only mode enabled)", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
            }
        }
    }

    private var statusSection: some View {
        Section {
            switch engine.progress {
            case .idle:
                Label("Ready to sync", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            case .enumerating:
                HStack {
                    ProgressView()
                    Text("Scanning photo library\u{2026}")
                        .foregroundStyle(.secondary)
                }
            case .uploading(let current, let total, let filename, let bytesSent, let bytesTotal):
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(
                        value: Double(current),
                        total: Double(total)
                    ) {
                        Text("Uploading \(current)/\(total)")
                            .font(.subheadline.monospacedDigit())
                    }
                    if bytesTotal > 0 {
                        let pct = Double(bytesSent) / Double(bytesTotal) * 100
                        Text("\(formattedBytes(Int(bytesSent)))/\(formattedBytes(Int(bytesTotal))) (\(Int(pct))%)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(filename)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            case .verifying(let current, let total):
                HStack {
                    ProgressView()
                    Text("Verifying \(current)/\(total)\u{2026}")
                        .foregroundStyle(.secondary)
                }
            case .paused(let current, let total):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Paused", systemImage: "pause.circle.fill")
                        .foregroundStyle(.orange)
                    Text("\(current)/\(total) files processed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .finished(let uploaded, let skipped, let failed):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Sync complete", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(finishedSummary(uploaded: uploaded, skipped: skipped, failed: failed))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .error(let msg):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Sync failed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Status")
        }
    }

    private var statsSection: some View {
        Section {
            LabeledContent("Device Photos") {
                Text("\(photoCount)")
                    .monospacedDigit()
            }
            LabeledContent("Synced") {
                Text("\(syncRecords.count)")
                    .monospacedDigit()
            }
            LabeledContent("Verified") {
                Text("\(syncRecords.filter(\.verified).count)")
                    .monospacedDigit()
            }
            LabeledContent("Remaining") {
                let remaining = max(0, photoCount - syncRecords.count)
                Text("\(remaining)")
                    .monospacedDigit()
                    .foregroundStyle(remaining > 0 ? .orange : .green)
            }
            LabeledContent("Photo Access") {
                photoAccessBadge
            }
        } header: {
            Text("Overview")
        }
    }

    private var controlsSection: some View {
        Section {
            if engine.isSyncing && !engine.isPaused {
                HStack {
                    Button {
                        engine.pause()
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "pause.fill")
                            Text("Pause")
                            Spacer()
                        }
                        .fontWeight(.semibold)
                    }

                    Button(role: .destructive) {
                        engine.cancel()
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "xmark")
                            Text("Cancel")
                            Spacer()
                        }
                        .fontWeight(.semibold)
                    }
                }
            } else if engine.isPaused {
                HStack {
                    Button {
                        engine.resume()
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "play.fill")
                            Text("Resume")
                            Spacer()
                        }
                        .fontWeight(.semibold)
                    }
                    .tint(.green)

                    Button(role: .destructive) {
                        engine.cancel()
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "xmark")
                            Text("Cancel")
                            Spacer()
                        }
                        .fontWeight(.semibold)
                    }
                }
            } else {
                Button(action: {
                    Task { await startSync() }
                }) {
                    HStack {
                        Spacer()
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("Sync Now")
                        Spacer()
                    }
                    .fontWeight(.semibold)
                }
                .disabled(!network.isSyncAllowed)
            }
        }
    }

    private var photoAccessBadge: some View {
        Group {
            switch photoAccess {
            case .authorized:
                Text("Full Access")
                    .foregroundStyle(.green)
            case .limited:
                Text("Limited")
                    .foregroundStyle(.orange)
            case .denied, .restricted:
                Text("Denied")
                    .foregroundStyle(.red)
            case .notDetermined:
                Text("Not Requested")
                    .foregroundStyle(.secondary)
            @unknown default:
                Text("Unknown")
            }
        }
        .font(.subheadline)
    }

    // MARK: - Actions

    private func startSync() async {
        await engine.runFullSync(modelContext: modelContext)
        BackgroundSync.shared.scheduleSyncIfNeeded()
        updatePhotoCount()
    }

    private func updatePhotoCount() {
        photoAccess = PhotoLibrary.shared.currentAuthStatus
        if photoAccess == .authorized || photoAccess == .limited {
            photoCount = PhotoLibrary.shared.allAssets().count
        }
    }

    // MARK: - Helpers

    private func finishedSummary(uploaded: Int, skipped: Int, failed: Int) -> String {
        var parts: [String] = []
        if uploaded > 0 { parts.append("\(uploaded) uploaded") }
        if skipped > 0 { parts.append("\(skipped) already synced") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: ", ")
    }

    private func formattedBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

#Preview {
    SyncStatusView()
        .environmentObject(AppState())
        .modelContainer(for: SyncRecord.self)
}
