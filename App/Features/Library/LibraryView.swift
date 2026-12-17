import SwiftUI
import ReaderCore
import ReaderPersistence

private enum LibraryChip: Hashable {
    case history, all, category(Int64)
}

private enum LibrarySort: String, CaseIterable { case title = "Title", unread = "Unread" }

struct LibraryView: View {
    @Environment(AppState.self) private var app
    @State private var kind: SourceKind = .manga
    @State private var chip: LibraryChip = .all
    @State private var entries: [LibraryEntry] = []
    @State private var history: [HistoryEntry] = []
    @State private var categories: [CategorySummary] = []
    @State private var query = ""
    @State private var searching = false
    @State private var sort: LibrarySort = .title
    @State private var creating = false
    @State private var newName = ""

    private var shown: [LibraryEntry] {
        var list = entries
        if !query.isEmpty { list = list.filter { $0.manga.title.localizedCaseInsensitiveContains(query) } }
        if sort == .unread { list.sort { $0.unreadCount > $1.unreadCount } }
        return list
    }

    private var taskKey: String { "\(kind.rawValue)|\(chip)" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    if searching {
                        HStack(spacing: 12) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
                            TextField("Filter library", text: $query).autocorrectionDisabled()
                        }
                        .font(.app(17)).padding(.horizontal, 20).frame(height: 54).glassCard(corner: 27)
                    }
                    content
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 130)
            }
            .appScreen()
            .mangaDestination()
        }
        .task(id: taskKey) { await observe() }
        .task(id: kind) { categories = (try? await app.db.categories(kind: kind)) ?? [] }
        .alert("New category", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName; newName = ""
                Task {
                    if !name.trimmingCharacters(in: .whitespaces).isEmpty {
                        _ = try? await app.db.createCategory(name: name)
                        categories = (try? await app.db.categories(kind: kind)) ?? []
                    }
                }
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            ScreenHeader(title: "Library", subtitle: "Everything you've saved") {
                HStack(spacing: 10) {
                    CircleIconButton(system: "magnifyingglass") {
                        searching.toggle(); if !searching { query = "" }
                    }
                    Menu {
                        Picker("Sort", selection: $sort) {
                            ForEach(LibrarySort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease").font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Theme.accent).frame(width: 54, height: 54)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                }
            }
            PillSelector(items: [PillItem(id: SourceKind.manga, title: "Manga", icon: "book.closed"),
                                 PillItem(id: SourceKind.comic, title: "Comics", icon: "text.bubble")],
                         selection: $kind)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Menu {
                        Button("New category", systemImage: "plus") { creating = true }
                    } label: {
                        Image(systemName: "gearshape").font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.85)).frame(width: 48, height: 48)
                            .background(Color.white.opacity(0.06), in: Circle())
                            .overlay(Circle().stroke(Theme.stroke))
                    }
                    Chip(title: "History", icon: "clock", selected: chip == .history) { chip = .history }
                    Chip(title: "All", selected: chip == .all) { chip = .all }
                    ForEach(categories) { c in
                        Chip(title: "\(c.name) (\(c.count))", selected: chip == .category(c.id)) { chip = .category(c.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if chip == .history {
            if history.isEmpty {
                EmptyState(icon: "clock", title: "No history", message: "Chapters you read will be listed here.")
            } else {
                ForEach(history, id: \.manga.key) { entry in
                    NavigationLink(value: entry.manga) { HistoryCard(entry: entry) }.buttonStyle(.plain)
                }
            }
        } else if shown.isEmpty {
            EmptyState(icon: "books.vertical",
                       title: query.isEmpty ? "Your library is empty" : "No matches",
                       message: query.isEmpty
                           ? "Open a series and tap Add to Library to keep it here."
                           : "Nothing in your library matches “\(query)”.")
        } else {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                ForEach(shown, id: \.manga.key) { e in
                    NavigationLink(value: e.manga) { CoverCard(manga: e.manga, width: 140, badge: e.unreadCount) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func observe() async {
        switch chip {
        case .history:
            history = (try? await app.db.readingHistory(kind: kind)) ?? []
        case .all, .category:
            var categoryId: Int64?
            if case .category(let id) = chip { categoryId = id }
            do {
                for try await list in app.db.observeLibrary(kind: kind, categoryId: categoryId) {
                    entries = list
                }
            } catch { entries = [] }
        }
    }
}
