import SwiftUI
import Observation
import ReaderCore

@Observable
final class BrowseViewModel {
    var catalog = Catalog()
    var hasSource = true
    var loading = false
    var message: String?

    func load(kind: SourceKind, app: AppState) async {
        loading = true
        defer { loading = false }
        let sources = (try? await app.db.installedSources()) ?? []
        hasSource = sources.contains { $0.enabled && $0.section == kind }
        guard hasSource else { catalog = Catalog(); return }
        do {
            catalog = try await app.gateway.catalog(kind: kind)
            message = nil
        } catch {
            message = describe(error)
        }
    }
}

struct BrowseView: View {
    let kind: SourceKind
    @Environment(AppState.self) private var app
    @State private var model = BrowseViewModel()
    @State private var showSearch = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 26) {
                    ScreenHeader(title: kind.displayName, subtitle: greeting()) {
                        CircleIconButton(system: "magnifyingglass") { showSearch = true }
                    }
                    content
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 130)
            }
            .refreshable { await model.load(kind: kind, app: app) }
            .appScreen()
            .mangaDestination()
            .navigationDestination(isPresented: $showSearch) { SearchView(kind: kind) }
        }
        .task(id: kind) { await model.load(kind: kind, app: app) }
    }

    @ViewBuilder private var content: some View {
        if !model.hasSource {
            EmptyState(icon: "puzzlepiece.extension",
                       title: "No \(kind.displayName.lowercased()) sources enabled",
                       message: "This app ships with no content. Add a source repository in Extensions, then enable a source.",
                       actionTitle: "Open Extensions") { app.showProfile = true }
        } else if let message = model.message {
            EmptyState(icon: "exclamationmark.triangle", title: "Couldn't load", message: message,
                       actionTitle: "Try again") { Task { await model.load(kind: kind, app: app) } }
        } else if model.loading && model.catalog.featured.isEmpty && model.catalog.sections.isEmpty {
            ProgressView().tint(Theme.accent).padding(.top, 60)
        } else {
            ForEach(model.catalog.warnings, id: \.self) { w in
                Text(w).font(.app(13)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !model.catalog.featured.isEmpty { HeroCarousel(items: model.catalog.featured) }
            ForEach(model.catalog.sections) { section in
                VStack(spacing: 14) {
                    SectionTitle(text: section.title)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(section.items) { manga in
                                NavigationLink(value: manga) { CoverCard(manga: manga) }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct HeroCarousel: View {
    let items: [Manga]
    @State private var index = 0

    var body: some View {
        VStack(spacing: 16) {
            TabView(selection: $index) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, manga in
                    NavigationLink(value: manga) { HeroCard(manga: manga) }
                        .buttonStyle(.plain).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 540)

            HStack(spacing: 10) {
                ForEach(items.indices, id: \.self) { i in
                    Circle().fill(i == index ? Theme.accent : Color.white.opacity(0.18))
                        .frame(width: i == index ? 14 : 10, height: i == index ? 14 : 10)
                }
            }
            .animation(.easeOut(duration: 0.2), value: index)
        }
    }
}

struct HeroCard: View {
    let manga: Manga
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RemoteImage(url: manga.coverURL, sourceId: manga.key.sourceId)
                .frame(height: 340)
                .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
            HStack {
                Text(manga.title).font(.app(21, .medium)).lineLimit(1)
                Spacer(minLength: 8)
                if let r = manga.rating { RatingChip(score: r) }
            }
            .padding(.horizontal, 12)
            HStack(alignment: .top) {
                Text(manga.summary ?? "No description available.")
                    .font(.app(16)).foregroundStyle(.white.opacity(0.8)).lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 12)
                Image(systemName: "arrow.up.right").font(.system(size: 18, weight: .medium))
            }
            .padding(18)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(.horizontal, 6)
        }
        .padding(8)
    }
}

struct SearchView: View {
    let kind: SourceKind
    @Environment(AppState.self) private var app
    @State private var query = ""
    @State private var results: [Manga] = []
    @State private var message: String?
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
                    TextField("Search \(kind.displayName.lowercased())", text: $query)
                        .focused($focused).submitLabel(.search).autocorrectionDisabled()
                }
                .font(.app(18)).padding(.horizontal, 20).frame(height: 60).glassCard(corner: 30)

                if let message {
                    Text(message).font(.app(15)).foregroundStyle(Theme.textSecondary)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                        ForEach(results) { m in
                            NavigationLink(value: m) { CoverCard(manga: m, width: 140) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16).padding(.bottom, 40)
        }
        .appScreen()
        .onAppear { focused = true }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { results = []; message = nil; return }
            try? await Task.sleep(for: .milliseconds(450))     // debounce; cancelled when query changes
            if Task.isCancelled { return }
            do { results = try await app.gateway.search(kind: kind, query: q); message = nil }
            catch { message = describe(error) }
        }
    }
}
