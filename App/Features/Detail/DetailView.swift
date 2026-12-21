import SwiftUI
import ReaderCore
import ReaderPersistence

struct ReaderRoute: Identifiable {
    let id = UUID()
    let chapters: [Chapter]        // reading order, oldest first
    let index: Int
    let settings: ReaderSettings
}

struct DetailView: View {
    let key: ItemKey
    let seed: Manga?
    @Environment(AppState.self) private var app

    @State private var manga: Manga?
    @State private var rows: [ChapterRow] = []
    @State private var section: SourceKind = .manga
    @State private var inLibrary = false
    @State private var loading = false
    @State private var message: String?
    @State private var route: ReaderRoute?

    @AppStorage("chapters.sort") private var sortRaw = ChapterSort.number.rawValue
    @AppStorage("chapters.ascending") private var ascending = false
    @AppStorage("chapters.filter") private var filterRaw = ChapterFilter.all.rawValue
    @State private var query = ""
    @State private var searching = false
    @State private var selecting = false
    @State private var selection = Set<ItemKey>()

    private var options: ChapterListOptions {
        ChapterListOptions(sort: ChapterSort(rawValue: sortRaw) ?? .number, ascending: ascending,
                           filter: ChapterFilter(rawValue: filterRaw) ?? .all, query: query)
    }
    private var visible: [ChapterRow] { options.apply(rows) }
    private var readingOrder: [ChapterRow] { ChapterListOptions.readingOrder(rows) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let m = manga ?? seed { header(m) }
                if let message {
                    Text(message).font(.app(14)).foregroundStyle(Theme.textSecondary)
                    if app.challengedSources[key.sourceId] != nil {
                        Button { app.beginVerification(sourceId: key.sourceId) } label: {
                            Label("Verify access", systemImage: "checkmark.shield").font(.app(15, .semibold))
                                .foregroundStyle(Theme.accentInk).padding(.horizontal, 18).frame(height: 42)
                                .background(Theme.accent, in: Capsule())
                        }
                    }
                }
                resumeButton
                chapterToolbar
                chapterList
            }
            .padding(16).padding(.bottom, selecting ? 110 : 40)
        }
        .background(AppBackground())
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if selecting { selectionBar } }
        .task { await load() }
        .onChange(of: app.verifyEpoch) { _, _ in
            if message != nil { Task { await load() } }     // a browser check was just passed: try again
        }
        .task {
            // keep the list's download icons live while chapters download
            do { for try await _ in app.db.observeDownloads() { await reloadRows() } } catch {}
        }
        .fullScreenCover(item: $route, onDismiss: { Task { await reloadRows() } }) { r in
            ReaderView(manga: manga ?? seed ?? Manga(key: key, title: ""), chapters: r.chapters,
                       startIndex: r.index, kind: section, settings: r.settings)
                .environment(app)
        }
    }

    // MARK: Header

    private func header(_ m: Manga) -> some View {
        VStack(alignment: .leading, spacing: 18) {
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
                Label(inLibrary ? "In Library" : "Add to Library", systemImage: inLibrary ? "checkmark" : "plus")
                    .font(.app(17, .semibold))
                    .foregroundStyle(inLibrary ? .white : Theme.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(inLibrary ? Color.white.opacity(0.1) : Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            if let s = m.summary { Text(s).font(.app(16)).foregroundStyle(.white.opacity(0.8)) }
            if !m.genres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(m.genres, id: \.self) { g in
                            Text(g).font(.app(14)).padding(.horizontal, 14).frame(height: 32)
                                .background(Color.white.opacity(0.07), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    // MARK: Chapter list

    @ViewBuilder private var resumeButton: some View {
        let order = readingOrder
        if !order.isEmpty {
            let target = order.first { !$0.isRead } ?? order[0]
            let started = order.contains { $0.isRead || $0.lastPage != nil }
            Button { open(target) } label: {
                HStack {
                    Image(systemName: "play.fill")
                    Text(started ? "Continue \(target.chapter.name)" : "Start reading").lineLimit(1)
                }
                .font(.app(17, .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(Theme.stroke))
            }
            .buttonStyle(.plain)
        }
    }

    private var chapterToolbar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SectionTitle(text: "Chapters (\(visible.count)\(visible.count == rows.count ? "" : " of \(rows.count)"))")
                toolbarButton("magnifyingglass", active: searching) {
                    searching.toggle(); if !searching { query = "" }
                }
                Menu {
                    Picker("Sort by", selection: $sortRaw) {
                        ForEach(ChapterSort.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    Divider()
                    Button { ascending.toggle() } label: {
                        Label(ascending ? "Ascending (oldest first)" : "Descending (newest first)",
                              systemImage: ascending ? "arrow.up" : "arrow.down")
                    }
                } label: {
                    Image(systemName: ascending ? "arrow.up.arrow.down.circle" : "arrow.up.arrow.down.circle.fill")
                        .font(.system(size: 20)).foregroundStyle(Theme.accent)
                        .frame(width: 46, height: 46).background(Color.white.opacity(0.08), in: Circle())
                }
                toolbarButton("checkmark.circle", active: selecting) {
                    selecting.toggle(); selection = []
                }
            }
            if searching {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
                    TextField("Search chapters", text: $query).autocorrectionDisabled()
                }
                .font(.app(17)).padding(.horizontal, 18).frame(height: 50).glassCard(corner: 25)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(ChapterFilter.allCases, id: \.rawValue) { f in
                        Chip(title: f.title, selected: filterRaw == f.rawValue) { filterRaw = f.rawValue }
                    }
                }
            }
        }
    }

    private func toolbarButton(_ icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 20))
                .foregroundStyle(active ? Theme.accentInk : Theme.accent)
                .frame(width: 46, height: 46)
                .background(active ? Theme.accent : Color.white.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var chapterList: some View {
        if loading && rows.isEmpty {
            ProgressView().tint(Theme.accent).frame(maxWidth: .infinity)
        } else if visible.isEmpty {
            Text(rows.isEmpty ? "No chapters yet." : "No chapters match the current filter.")
                .font(.app(15)).foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity).padding(.top, 8)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(visible) { row in
                    ChapterRowView(row: row, selecting: selecting, selected: selection.contains(row.id))
                        .onTapGesture { tap(row) }
                        .contextMenu { rowMenu(row) }
                }
            }
        }
    }

    @ViewBuilder private func rowMenu(_ row: ChapterRow) -> some View {
        Button(row.isRead ? "Mark as unread" : "Mark as read",
               systemImage: row.isRead ? "eye.slash" : "eye") { Task { await mark([row.id], read: !row.isRead) } }
        Button("Mark previous as read", systemImage: "checkmark.circle") {
            let order = readingOrder
            if let i = order.firstIndex(where: { $0.id == row.id }) {
                Task { await mark(order[..<i].map(\.id), read: true) }
            }
        }
        Button("Download", systemImage: "arrow.down.circle") { Task { await download([row.id]) } }
        Button("Select", systemImage: "checkmark.circle.fill") { selecting = true; selection = [row.id] }
    }

    private var selectionBar: some View {
        VStack(spacing: 12) {
            HStack {
                Text("\(selection.count) selected").font(.app(16, .medium))
                Spacer()
                Menu("Select") {
                    Button("All shown") { selection = Set(visible.map(\.id)) }
                    Button("All unread") { selection = Set(visible.filter { !$0.isRead }.map(\.id)) }
                    Button("None") { selection = [] }
                }
                .font(.app(16, .medium)).foregroundStyle(Theme.accent)
                Button("Done") { selecting = false; selection = [] }
                    .font(.app(16, .semibold)).foregroundStyle(Theme.accent)
            }
            HStack(spacing: 10) {
                actionButton("Mark read", "eye") { await mark(Array(selection), read: true) }
                actionButton("Mark unread", "eye.slash") { await mark(Array(selection), read: false) }
                actionButton("Download", "arrow.down.circle") { await download(Array(selection)) }
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Theme.stroke))
        .padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func actionButton(_ title: String, _ icon: String, _ action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 18))
                Text(title).font(.app(12, .medium))
            }
            .foregroundStyle(selection.isEmpty ? Theme.textSecondary : Theme.accentInk)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(selection.isEmpty ? Color.white.opacity(0.06) : Theme.accent, in: Capsule())
        }
        .disabled(selection.isEmpty)
    }

    // MARK: Actions

    private func tap(_ row: ChapterRow) {
        if selecting {
            if selection.contains(row.id) { selection.remove(row.id) } else { selection.insert(row.id) }
        } else {
            open(row)
        }
    }

    private func open(_ row: ChapterRow) {
        let order = readingOrder
        guard let index = order.firstIndex(where: { $0.id == row.id }) else { return }
        Task {
            let settings = (try? await app.db.readerOverride(for: key)) ?? app.readerSettings.settings(for: section)
            route = ReaderRoute(chapters: order.map(\.chapter), index: index, settings: settings)
        }
    }

    private func mark(_ keys: [ItemKey], read: Bool) async {
        try? await app.db.markChapters(keys, read: read)
        selection = []
        await reloadRows()
    }

    private func download(_ keys: [ItemKey]) async {
        await app.downloads.enqueue(keys)
        selection = []
        message = "Downloading \(keys.count) chapter\(keys.count == 1 ? "" : "s"). Progress is under Profile → Downloads."
        await reloadRows()
    }

    private func reloadRows() async {
        rows = (try? await app.db.chapterRows(of: key)) ?? rows
    }

    private func load() async {
        if let seed { try? await app.db.upsertManga(seed) }
        manga = try? await app.db.manga(key)
        rows = (try? await app.db.chapterRows(of: key)) ?? []
        inLibrary = (try? await app.db.isInLibrary(key)) ?? false
        section = (try? await app.db.sourceSection(key.sourceId)) ?? .manga
        loading = true
        defer { loading = false }
        do {
            let result = try await app.gateway.details(of: key)
            try await app.db.upsertManga(result.manga)
            try await app.db.syncChapters(of: key, with: result.chapters)
            manga = try await app.db.manga(key)
            rows = try await app.db.chapterRows(of: key)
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

struct ChapterRowView: View {
    let row: ChapterRow
    let selecting: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: 14) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(row.chapter.name).font(.app(17, .medium)).lineLimit(1)
                    .foregroundStyle(row.isRead ? Theme.textSecondary : .white)
                HStack(spacing: 6) {
                    if let d = row.chapter.dateUpload { Text(d.formatted(date: .abbreviated, time: .omitted)) }
                    if let s = row.chapter.scanlator { Text("· \(s)").lineLimit(1) }
                    if !row.isRead, let p = row.lastPage, p > 0 { Text("· page \(p + 1)") }
                }
                .font(.app(13)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            if let state = row.downloadState {
                switch state {
                case .done:
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
                case .running:
                    ProgressView().controlSize(.small).tint(Theme.accent)     // spinning: actively downloading
                case .queued:
                    Image(systemName: "clock").foregroundStyle(Theme.textSecondary)   // waiting its turn
                case .paused:
                    Image(systemName: "pause.circle").foregroundStyle(Theme.textSecondary)
                case .failed:
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
            }
            if row.isRead { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.textSecondary) }
        }
        .padding(16)
        .glassCard(corner: 22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(selected ? Theme.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
    }
}
