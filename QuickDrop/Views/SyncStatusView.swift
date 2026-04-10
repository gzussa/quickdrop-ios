import SwiftUI
import SwiftData
import Photos

@MainActor
struct SyncStatusView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var engine = SyncEngine.shared
    @Environment(\.modelContext) private var modelContext

    @Query private var syncRecords: [SyncRecord]
    @State private var photoCount: Int = 0
    @State private var photoAccess: PHAuthorizationStatus = .notDetermined

    var body: some View {
        NavigationStack {
            List {
                statusSection
                statsSection
                syncButton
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

    private var statusSection: some View {
        Section {
            switch engine.progress {
            case .idle:
                Label("Ready to sync", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            case .enumerating:
                HStack {
                    ProgressView()
                    Text("Scanning photo library…")
                        .foregroundStyle(.secondary)
                }
            case .uploading(let current, let total, let filename):
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(
                        value: Double(current),
                        total: Double(total)
                    ) {
                        Text("Uploading \(current)/\(total)")
                            .font(.subheadline.monospacedDigit())
                    }
                    Text(filename)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            case .verifying(let current, let total):
                HStack {
                    ProgressView()
                    Text("Verifying \(current)/\(total)…")
                        .foregroundStyle(.secondary)
                }
            case .finished(let uploaded, let skipped, let failed):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Sync complete", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("\(uploaded) uploaded, \(skipped) already synced, \(failed) failed")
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

    private var syncButton: some View {
        Section {
            Button(action: {
                Task { await startSync() }
            }) {
                HStack {
                    Spacer()
                    if engine.isSyncing {
                        ProgressView()
                            .padding(.trailing, 8)
                        Text("Syncing…")
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("Sync Now")
                    }
                    Spacer()
                }
                .fontWeight(.semibold)
            }
            .disabled(engine.isSyncing)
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
}

#Preview {
    SyncStatusView()
        .environmentObject(AppState())
        .modelContainer(for: SyncRecord.self)
}
