import SwiftUI
import ReaderCore
import ReaderPersistence

struct HistoryCard: View {
    let entry: HistoryEntry
    var body: some View {
        HStack(spacing: 0) {
            RemoteImage(url: entry.manga.coverURL, sourceId: entry.manga.key.sourceId)
                .frame(width: 112).frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.chapterNumber.map { "Chapter \(Self.format($0))" } ?? "Chapter")
                    .font(.app(15, .medium)).foregroundStyle(Theme.accentInk)
                    .padding(.horizontal, 14).frame(height: 32).background(Theme.accent, in: Capsule())
                Text(entry.chapterName).font(.app(19, .medium)).lineLimit(1)
                Text(entry.manga.title).font(.app(16)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: 4)
                HStack {
                    Text(entry.readAt.formatted(.relative(presentation: .named)))
                    Spacer()
                    Text(entry.completed ? "Finished" : "\(entry.pagesLeft) pages left")
                }
                .font(.app(14)).foregroundStyle(Theme.textSecondary)
                ProgressView(value: entry.fraction).tint(Theme.accent)
            }
            .padding(16)
        }
        .frame(height: 168)
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .glassCard(corner: 32)
    }

    static func format(_ n: Double) -> String {
        n == n.rounded() ? String(Int(n)) : String(n)
    }
}

struct HomeView: View {
    @Environment(AppState.self) private var app
    @State private var history: [HistoryEntry] = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    ScreenHeader(title: "Home", subtitle: greeting())
                    if history.isEmpty && loaded {
                        EmptyState(icon: "book", title: "Nothing here yet",
                                   message: "Chapters you start reading will show up here so you can jump back in.",
                                   actionTitle: "Browse manga") { app.tab = .manga }
                    } else {
                        if !history.isEmpty { SectionTitle(text: "Continue reading") }
                        ForEach(history.prefix(8), id: \.manga.key) { entry in
                            NavigationLink(value: entry.manga) { HistoryCard(entry: entry) }.buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 130)
            }
            .appScreen()
            .mangaDestination()
        }
        .task {
            history = (try? await app.db.readingHistory(limit: 8)) ?? []
            loaded = true
        }
    }
}
