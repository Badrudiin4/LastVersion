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

/// The For you page: pick Manga or Comics, pick which source(s) feed it, and continue where you left off.
struct HomeView: View {
    @Environment(AppState.self) private var app
    @AppStorage("home.kind") private var kindRaw = SourceKind.manga.rawValue
    @AppStorage("home.layout") private var layoutRaw = HomeLayout.rails.rawValue
    @AppStorage("home.columns") private var columns = 0
    @AppStorage("home.sectionLimit") private var limit = 0
    @AppStorage("home.showTitles") private var showTitles = true
    @AppStorage("home.showRatings") private var showRatings = true
    @AppStorage("home.continueCount") private var continueCount = 3
    @AppStorage("home.showSourceChips") private var showSourceChips = true
    @AppStorage("home.showGreeting") private var showGreeting = true
    @State private var model = BrowseViewModel()
    @State private var history: [HistoryEntry] = []
    @State private var contentWidth: CGFloat = 0
    @State private var showCustomize = false

    private var catalogLayout: CatalogLayout {
        CatalogLayout(grid: layoutRaw == HomeLayout.grid.rawValue, columns: columns, limit: limit,
                      showTitles: showTitles, showRatings: showRatings, width: contentWidth)
    }

    private var kind: SourceKind { SourceKind(rawValue: kindRaw) ?? .manga }
    private var loadKey: String {
        "\(kindRaw)|\(app.scope.selected(kind) ?? "all")|\(app.scope.version)|\(app.runtimeEpoch)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    ScreenHeader(title: "For you", subtitle: showGreeting ? greeting() : "") {
                        HStack(spacing: 8) {
                            Button { showCustomize = true } label: {
                                Image(systemName: "slider.horizontal.3").font(.system(size: 19, weight: .medium))
                                    .foregroundStyle(Theme.accent).frame(width: 54, height: 54)
                                    .background(Color.white.opacity(0.08), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Customize For you")
                            SearchLinkButton(kind: kind)
                        }
                    }
                    PillSelector(items: [PillItem(id: SourceKind.manga, title: "Manga", icon: "book.closed"),
                                         PillItem(id: SourceKind.comic, title: "Comics", icon: "text.bubble")],
                                 selection: Binding(get: { kind }, set: { kindRaw = $0.rawValue }))
                    if showSourceChips {
                        SourceScopeChips(sources: model.sources, selected: app.scope.selected(kind)) {
                            app.scope.select($0, for: kind)
                        }
                    }
                    if continueCount > 0, !history.isEmpty {
                        SectionTitle(text: "Continue reading")
                        ForEach(history.prefix(continueCount), id: \.manga.key) { entry in
                            NavigationLink(value: entry.manga) { HistoryCard(entry: entry) }.buttonStyle(.plain)
                        }
                    }
                    CatalogContent(kind: kind, model: model, showHero: false, layout: catalogLayout)
                }
                .background(WidthProbe(width: $contentWidth))
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 130)
            }
            .refreshable { await model.load(kind: kind, app: app) }
            .appScreen()
            .mangaDestination()
            .searchRouteDestination()
        }
        .sheet(isPresented: $showCustomize) {
            HomeSettingsSheet()
                .presentationDetents([.large])
                .presentationCornerRadius(44)
                .presentationBackground(Theme.bgBase)
        }
        .task(id: loadKey) {
            await model.load(kind: kind, app: app)
            history = (try? await app.db.readingHistory(kind: kind, limit: 6)) ?? []
        }
    }
}
