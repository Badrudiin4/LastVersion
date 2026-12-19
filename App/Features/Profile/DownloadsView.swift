import SwiftUI
import ReaderCore
import ReaderPersistence

struct DownloadsView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [DownloadRow] = []

    private var storage: String {
        ByteCountFormatter.string(fromByteCount: Int64(rows.filter { $0.state == .done }.map(\.bytes).reduce(0, +)), countStyle: .file)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 14) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold))
                            .frame(width: 54, height: 54).background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    Text("Downloads").font(.app(26, .semibold))
                    Spacer()
                    Menu {
                        Button("Retry failed", systemImage: "arrow.clockwise") { Task { await app.downloads.retry() } }
                        Button("Delete all", systemImage: "trash", role: .destructive) {
                            Task { await app.downloads.delete(rows.map(\.key)) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 54, height: 54).background(Color.white.opacity(0.08), in: Circle())
                    }
                }
                .padding(12).glassCard(corner: 38)

                HStack {
                    Label("Stored on this device", systemImage: "internaldrive").font(.app(15)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(storage).font(.app(17, .medium))
                }
                .padding(18).glassCard(corner: 26)

                ToggleRow(title: "Pause downloads", subtitle: "Queued chapters wait until you resume.",
                          isOn: Binding(get: { app.downloadsPaused }, set: { app.setDownloadsPaused($0) }))
                    .padding(18).glassCard(corner: 26)

                if rows.isEmpty {
                    EmptyState(icon: "arrow.down.circle", title: "No downloads",
                               message: "Open a series, choose Select, pick chapters and tap Download.")
                }
                ForEach(rows) { row in downloadRow(row) }
            }
            .padding(16).padding(.bottom, 40)
        }
        .appScreen()
        .task {
            do { for try await list in app.db.observeDownloads() { rows = list } } catch {}
        }
    }

    private func downloadRow(_ r: DownloadRow) -> some View {
        HStack(spacing: 14) {
            RemoteImage(url: r.coverURL, sourceId: r.key.sourceId)
                .frame(width: 56, height: 80).clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(r.mangaTitle).font(.app(16, .medium)).lineLimit(1)
                Text(r.chapterName).font(.app(14)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                switch r.state {
                case .done:
                    Text("Saved · \(ByteCountFormatter.string(fromByteCount: Int64(r.bytes), countStyle: .file))")
                        .font(.app(13)).foregroundStyle(Theme.accent)
                case .failed:
                    Text("Failed. Tap ⋯ to retry").font(.app(13)).foregroundStyle(.red)
                case .queued, .paused:
                    Text("Waiting…").font(.app(13)).foregroundStyle(Theme.textSecondary)
                case .running:
                    ProgressView(value: r.fraction).tint(Theme.accent)
                    Text("\(r.pagesDone) of \(r.pagesTotal) pages").font(.app(12)).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: 4)
            Menu {
                if r.state == .failed { Button("Retry", systemImage: "arrow.clockwise") { Task { await app.downloads.retry([r.key]) } } }
                Button("Delete", systemImage: "trash", role: .destructive) { Task { await app.downloads.delete([r.key]) } }
            } label: {
                Image(systemName: "ellipsis").frame(width: 40, height: 40).background(Color.white.opacity(0.07), in: Circle())
            }
            .foregroundStyle(.white)
        }
        .padding(14).glassCard(corner: 26)
    }
}
