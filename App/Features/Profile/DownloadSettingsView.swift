import SwiftUI
import ReaderCore
import ReaderPersistence
import ReaderRuntime

struct DownloadSettingsView: View {
    @Environment(AppState.self) private var app
    @State private var rows: [DownloadRow] = []
    @State private var confirmClearAll = false
    @State private var notice: String?

    private var used: Int { rows.filter { $0.state == .done }.map(\.bytes).reduce(0, +) }
    private var queued: Int { rows.filter { $0.state == .queued || $0.state == .running }.count }
    private var failed: Int { rows.filter { $0.state == .failed }.count }
    private func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    var body: some View {
        @Bindable var store = app.downloadSettings
        ScrollView {
            VStack(spacing: 16) {
                SettingsCard("Overview") {
                    HStack { Text("Saved on this device").font(.app(16)); Spacer(); Text(size(used)).font(.app(17, .medium)) }
                    HStack { Text("Waiting or running").font(.app(16)); Spacer(); Text("\(queued)").font(.app(17, .medium)) }
                    if failed > 0 {
                        HStack {
                            Text("Failed").font(.app(16)).foregroundStyle(.red); Spacer()
                            Button("Retry all") { Task { await app.downloads.retry() } }
                                .font(.app(15, .semibold)).foregroundStyle(Theme.accent)
                        }
                    }
                    NavigationLink { DownloadsView() } label: {
                        HStack { Text("Open queue").font(.app(16, .medium)); Spacer(); Image(systemName: "chevron.right") }
                            .foregroundStyle(Theme.accent)
                    }
                }

                SettingsCard("Queue") {
                    ToggleRow(title: "Pause downloads", subtitle: "Nothing downloads until you resume.",
                              isOn: Binding(get: { app.downloadsPaused }, set: { app.setDownloadsPaused($0) }))
                    ToggleRow(title: "Wi-Fi only", subtitle: "Waits on cellular and Personal Hotspot.", isOn: $store.settings.wifiOnly)
                    Stepper("Pages at once: \(store.settings.pagesInFlight)", value: $store.settings.pagesInFlight, in: 1...6)
                        .font(.app(17))
                    ToggleRow(title: "Notify when finished", isOn: $store.settings.notifyWhenDone)
                }

                SettingsCard("Storage",
                             footer: "Cleanup only removes chapters you have already read, oldest first. Unread downloads are never deleted automatically.") {
                    HStack {
                        Text("Storage limit").font(.app(17))
                        Spacer()
                        Picker("Storage limit", selection: $store.settings.storageLimitMB) {
                            Text("No limit").tag(0)
                            Text("1 GB").tag(1_000); Text("2 GB").tag(2_000)
                            Text("5 GB").tag(5_000); Text("10 GB").tag(10_000)
                        }
                        .pickerStyle(.menu).tint(Theme.accent)
                    }
                    ToggleRow(title: "Delete after reading", subtitle: "Removes a chapter when you finish it and close the reader.",
                              isOn: $store.settings.deleteAfterReading)
                    Button {
                        Task { let n = await app.downloads.clearRead(); notice = n == 0 ? "No read chapters to remove." : "Removed \(n) read chapter\(n == 1 ? "" : "s")." }
                    } label: {
                        Label("Delete read chapters", systemImage: "checkmark.circle").font(.app(16, .medium))
                    }
                    .foregroundStyle(Theme.accent)
                    Button(role: .destructive) { confirmClearAll = true } label: {
                        Label("Delete all downloads", systemImage: "trash").font(.app(16, .medium))
                    }
                    if let notice { Text(notice).font(.app(13)).foregroundStyle(Theme.textSecondary) }
                }
            }
            .padding(16).padding(.bottom, 40)
        }
        .background(AppBackground())
        .navigationTitle("Download manager")
        .navigationBarTitleDisplayMode(.inline)
        .task { do { for try await list in app.db.observeDownloads() { rows = list } } catch {} }
        .confirmationDialog("Delete every downloaded chapter?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { Task { await app.downloads.deleteAll(); notice = "All downloads removed." } }
        }
    }
}
