import SwiftUI
import SwiftData

@MainActor
struct CleanupView: View {
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var engine = SyncEngine.shared

    @State private var candidates: [SyncRecord] = []
    @State private var selectedIDs: Set<String> = []
    @State private var isDeleting = false
    @State private var showConfirmation = false
    @State private var lastResult: String?

    var body: some View {
        NavigationStack {
            Group {
                if candidates.isEmpty {
                    ContentUnavailableView(
                        "No Cleanup Available",
                        systemImage: "sparkles",
                        description: Text("Photos that are verified on the server will appear here for optional cleanup.")
                    )
                } else {
                    candidateList
                }
            }
            .navigationTitle("Cleanup")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh") {
                        loadCandidates()
                    }
                }
            }
            .onAppear {
                loadCandidates()
            }
            .alert("Delete from Device?", isPresented: $showConfirmation) {
                Button("Delete \(selectedIDs.count) Items", role: .destructive) {
                    Task { await performDeletion() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("These \(selectedIDs.count) photos/videos have been verified on the server. They will be moved to your Recently Deleted album.")
            }
        }
    }

    // MARK: - Subviews

    private var candidateList: some View {
        List(selection: $selectedIDs) {
            Section {
                ForEach(candidates, id: \.localIdentifier) { record in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.filename)
                                .font(.body)
                                .lineLimit(1)
                            HStack(spacing: 12) {
                                Text(formattedSize(record.fileSize))
                                if let date = record.creationDate {
                                    Text(date, style: .date)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                            .font(.title3)
                    }
                }
            } header: {
                Text("\(candidates.count) verified items (\(formattedSize(totalSize)))")
            } footer: {
                Text("Only photos and videos confirmed on the server are listed. Deleting moves them to Recently Deleted (30 days to recover).")
            }

            if !selectedIDs.isEmpty {
                Section {
                    Button(role: .destructive) {
                        showConfirmation = true
                    } label: {
                        HStack {
                            Spacer()
                            if isDeleting {
                                ProgressView()
                                    .padding(.trailing, 8)
                            }
                            Image(systemName: "trash")
                            Text("Delete \(selectedIDs.count) from Device")
                            Spacer()
                        }
                        .fontWeight(.semibold)
                    }
                    .disabled(isDeleting)
                }
            }

            if let lastResult {
                Section {
                    Text(lastResult)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .environment(\.editMode, .constant(.active))
    }

    // MARK: - Actions

    private func loadCandidates() {
        candidates = engine.cleanupCandidates(modelContext: modelContext)
        selectedIDs = Set(candidates.map(\.localIdentifier))
    }

    private func performDeletion() async {
        isDeleting = true
        let toDelete = candidates.filter { selectedIDs.contains($0.localIdentifier) }
        let count = await engine.deleteVerifiedAssets(records: toDelete)
        lastResult = count > 0
            ? "Deleted \(count) items from your device."
            : "Deletion was cancelled or failed."
        isDeleting = false
        loadCandidates()
    }

    // MARK: - Helpers

    private var totalSize: Int {
        candidates.reduce(0) { $0 + $1.fileSize }
    }

    private func formattedSize(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

#Preview {
    CleanupView()
        .environmentObject(AppState())
        .modelContainer(for: SyncRecord.self)
}
