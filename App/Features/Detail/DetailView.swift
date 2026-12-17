import SwiftUI
import ReaderCore
import ReaderPersistence

struct DetailView: View {
    let key: ItemKey
    let seed: Manga?
    @Environment(AppState.self) private var app
    @State private var manga: Manga?
    @State private var chapters: [Chapter] = []
    @State private var inLibrary = false
    @State private var loading = false
    @State private var message: String?
    @State private var readerNotice = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let m = manga ?? seed {
                    HStack(alignment: .top, spacing: 16) {
                        RemoteImage(url: m.coverURL, sourceId: key.sourceId)
                            .frame(width: 130, height: 185)
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(m.title).font(.app(24, .semibold))
                            if let a = m.author { Text(a).font(.app(16)).foregroundStyle(Theme.textSecondary) }
                            if m.status != .unknown {
                                Text(m.status.rawValue.capitalized).font(.app(14, .medium))
                                    .padding(.horizontal, 12).frame(height: 30)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                            if let r = m.rating { RatingChip(score: r) }
                        }
                    }
                    Button { Task { await toggleLibrary(m) } } label: {
                        Label(inLibrary ? "In Library" : "Add to Library",
                              systemImage: inLibrary ? "checkmark" : "plus")
                            .font(.app(17, .semibold))
                            .foregroundStyle(inLibrary ? .white : Theme.accentInk)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(inLibrary ? Color.white.opacity(0.1) : Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if let s = m.summary { Text(s).font(.app(16)).foregroundStyle(.white.opacity(0.8)) }
                    if !m.genres.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack { ForEach(m.genres, id: \.self) { g in
                                Text(g).font(.app(14)).padding(.horizontal, 14).frame(height: 32)
                                    .background(Color.white.opacity(0.07), in: Capsule())
                            } }
                        }
                    }
                }

                if let message {
                    Text(message).font(.app(14)).foregroundStyle(Theme.textSecondary)
                }

                SectionTitle(text: "Chapters (\(chapters.count))")
                if loading && chapters.isEmpty { ProgressView().tint(Theme.accent).frame(maxWidth: .infinity) }
                LazyVStack(spacing: 10) {
                    ForEach(chapters) { c in
                        Button { readerNotice = true } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(c.name).font(.app(17, .medium)).lineLimit(1)
                                    if let d = c.dateUpload {
                                        Text(d.formatted(date: .abbreviated, time: .omitted))
                                            .font(.app(13)).foregroundStyle(Theme.textSecondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Theme.textSecondary)
                            }
                            .padding(16).glassCard(corner: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16).padding(.bottom, 40)
        }
        .background(AppBackground())
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("Reader coming next", isPresented: $readerNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The reader engine is the next build phase; chapters will open here.")
        }
    }

    private func load() async {
        if let seed { try? await app.db.upsertManga(seed) }
        manga = try? await app.db.manga(key)
        chapters = (try? await app.db.chapters(of: key)) ?? []
        inLibrary = (try? await app.db.isInLibrary(key)) ?? false
        loading = true
        defer { loading = false }
        do {
            let result = try await app.gateway.details(of: key)
            try await app.db.upsertManga(result.manga)
            try await app.db.syncChapters(of: key, with: result.chapters)
            manga = try await app.db.manga(key)
            chapters = try await app.db.chapters(of: key)
            message = nil
        } catch {
            message = describe(error)
        }
    }

    private func toggleLibrary(_ m: Manga) async {
        let target = !inLibrary
        try? await app.db.upsertManga(m)
        try? await app.db.setInLibrary(key, target)
        inLibrary = target
    }
}
