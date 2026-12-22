import SwiftUI
import Observation
import ReaderCore
import ReaderPersistence

/// One navigation mechanism for everything on this stack: value-based routes. (Mixing an
/// `isPresented` destination with value links made result taps pop back to the search screen.)
struct SearchRoute: Hashable { let kind: SourceKind }

@Observable
final class BrowseViewModel {
    var catalog = Catalog()
    var sources: [InstalledSource] = []
    var loading = false
    var message: String?
    var hasSource: Bool { !sources.isEmpty }

    func load(kind: SourceKind, app: AppState) async {
        loading = true
        defer { loading = false }
        sources = ((try? await app.db.installedSources()) ?? [])
            .filter { $0.enabled && $0.section == kind && !$0.needsPermissionReview }
        guard !sources.isEmpty else { catalog = Catalog(); message = nil; return }
        let ids = app.scope.browseIds(kind: kind, sources: sources)
        guard !ids.isEmpty else {
            catalog = Catalog()
            message = "Every \(kind.displayName.lowercased()) source is switched off for For you. Pick a source above, or turn one on in Extensions."
            return
        }
        do {
            catalog = try await app.gateway.catalog(kind: kind, sources: ids)
            message = nil
        } catch {
            catalog = Catalog()
            message = describe(error)
        }
    }
}

struct SourceScopeChips: View {
    let sources: [InstalledSource]
    let selected: String?
    var allTitle = "For you"
    let onSelect: (String?) -> Void

    var body: some View {
        if sources.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Chip(title: allTitle, icon: "sparkles", selected: selected == nil || !sources.contains { $0.id == selected }) { onSelect(nil) }
                    ForEach(sources) { s in
                        Chip(title: s.manifest.name, selected: selected == s.id) { onSelect(s.id) }
                    }
                }
            }
        }
    }
}

extension View {
    func searchRouteDestination() -> some View {
        navigationDestination(for: SearchRoute.self) { SearchView(kind: $0.kind) }
    }
}

struct SearchLinkButton: View {
    let kind: SourceKind
    var body: some View {
        NavigationLink(value: SearchRoute(kind: kind)) {
            Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.accent).frame(width: 54, height: 54)
                .background(Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Rows (and optionally the hero) for a catalog. Shared by the Manga/Comics tabs and the For you page.
struct CatalogContent: View {
    let kind: SourceKind
    let model: BrowseViewModel
    var showHero = true
    var layout = CatalogLayout.rails
    @Environment(AppState.self) private var app

    var body: some View {
        if !model.hasSource {
            EmptyState(icon: "puzzlepiece.extension",
                       title: "No \(kind.displayName.lowercased()) sources enabled",
                       message: "This app ships with no content. Add a source repository in Extensions, then enable a source.",
                       actionTitle: "Open Extensions") { app.showProfile = true }
        } else if let message = model.message {
            EmptyState(icon: "exclamationmark.triangle", title: "Nothing to show", message: message)
        } else if model.loading && model.catalog.featured.isEmpty && model.catalog.sections.isEmpty {
            ProgressView().tint(Theme.accent).padding(.top, 60)
        } else {
            ForEach(model.catalog.warnings, id: \.self) { w in
                Text(w).font(.app(13)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            if showHero && !model.catalog.featured.isEmpty { HeroCarousel(items: model.catalog.featured) }
            ForEach(model.catalog.sections) { section in
                let items = layout.limit > 0 ? Array(section.items.prefix(layout.limit)) : section.items
                VStack(spacing: 14) {
                    SectionTitle(text: section.title)
                    if layout.grid {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: layout.gap, alignment: .top),
                                                 count: layout.columns > 0 ? layout.columns : 2),
                                  spacing: layout.gap) {
                            ForEach(items) { card($0) }
                        }
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: layout.columns == 0 ? 14 : layout.gap) {
                                ForEach(items) { card($0) }
                            }
                        }
                    }
                }
            }
        }
    }
}

extension CatalogContent {
    fileprivate func card(_ manga: Manga) -> some View {
        NavigationLink(value: manga) {
            CoverCard(manga: manga, width: layout.coverWidth ?? 150, compact: layout.compact,
                      showTitle: layout.showTitles, showRating: layout.showRatings)
        }
        .buttonStyle(.plain)
    }
}

struct BrowseView: View {
    let kind: SourceKind
    @Environment(AppState.self) private var app
    @State private var model = BrowseViewModel()

    private var loadKey: String {
        "\(kind.rawValue)|\(app.scope.selected(kind) ?? "all")|\(app.scope.version)|\(app.runtimeEpoch)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    ScreenHeader(title: kind.displayName, subtitle: greeting()) { SearchLinkButton(kind: kind) }
                    SourceScopeChips(sources: model.sources, selected: app.scope.selected(kind)) {
                        app.scope.select($0, for: kind)
                    }
                    CatalogContent(kind: kind, model: model)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 130)
            }
            .refreshable { await model.load(kind: kind, app: app) }
            .appScreen()
            .mangaDestination()
            .searchRouteDestination()
        }
        .task(id: loadKey) { await model.load(kind: kind, app: app) }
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
                Text(manga.summary ?? "Tap to open.")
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
    @State private var sources: [InstalledSource] = []
    @State private var scope: String?
    @State private var busy = false
    @FocusState private var focused: Bool

    private var names: [String: String] { Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.manifest.name) }) }
    private var showSourceNames: Bool { scope == nil && sources.count > 1 }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
                    TextField("Search \(kind.displayName.lowercased())", text: $query)
                        .focused($focused).submitLabel(.search).autocorrectionDisabled()
                    if busy { ProgressView().tint(Theme.accent) }
                }
                .font(.app(18)).padding(.horizontal, 20).frame(height: 60).glassCard(corner: 30)

                SourceScopeChips(sources: sources, selected: scope, allTitle: "All sources") { scope = $0 }

                if let message {
                    Text(message).font(.app(15)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                        ForEach(results) { m in
                            NavigationLink(value: m) {
                                CoverCard(manga: m, width: 140, caption: showSourceNames ? names[m.key.sourceId] : nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16).padding(.bottom, 40)
        }
        .appScreen()
        .task {
            sources = ((try? await app.db.installedSources()) ?? [])
                .filter { $0.enabled && $0.section == kind && !$0.needsPermissionReview }
            scope = app.scope.selected(kind)
            focused = true
        }
        .task(id: "\(query)|\(scope ?? "all")|\(sources.count)") {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { results = []; message = nil; return }
            let ids = app.scope.searchIds(selected: scope, sources: sources)
            guard !ids.isEmpty else {
                results = []
                message = sources.isEmpty ? "No \(kind.displayName.lowercased()) sources are enabled."
                                          : "Every source is excluded from search. Pick one above or include one in Extensions."
                return
            }
            try? await Task.sleep(for: .milliseconds(450))     // debounce; cancelled when the query changes
            if Task.isCancelled { return }
            busy = true
            defer { busy = false }
            do {
                let found = try await app.gateway.search(kind: kind, query: q, sources: ids)
                if Task.isCancelled { return }
                results = found
                message = found.isEmpty ? "No results for “\(q)”." : nil
            } catch {
                if Task.isCancelled { return }
                results = []; message = describe(error)
            }
        }
    }
}
