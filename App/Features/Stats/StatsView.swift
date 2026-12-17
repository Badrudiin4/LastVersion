import SwiftUI
import ReaderCore
import ReaderPersistence

private enum StatsFilter: Hashable {
    case all, manga, comic
    var kind: SourceKind? {
        switch self { case .all: return nil; case .manga: return .manga; case .comic: return .comic }
    }
}

private struct Rank { let name: String; let icon: String; let hours: Double }

private let ranks: [Rank] = [
    Rank(name: "Newcomer", icon: "🔖", hours: 0),
    Rank(name: "Page Turner", icon: "📖", hours: 10),
    Rank(name: "Bookworm", icon: "🐛", hours: 25),
    Rank(name: "Archivist", icon: "🗂️", hours: 50),
    Rank(name: "Grand Librarian", icon: "🏛️", hours: 100),
]

struct StatsView: View {
    @Environment(AppState.self) private var app
    @State private var filter: StatsFilter = .all
    @State private var stats = ReadingStats()
    @State private var selectedDay = Date()

    private var hours: Double { Double(stats.totalSeconds) / 3600 }
    private var rankIndex: Int { ranks.lastIndex { hours >= $0.hours } ?? 0 }
    private var nextHours: Double { rankIndex + 1 < ranks.count ? ranks[rankIndex + 1].hours : max(hours, 1) }
    private var xp: Int { stats.chaptersRead * 2 + stats.totalSeconds / 300 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 14) {
                        ScreenHeader(title: "Stats", subtitle: "Your reading statistics")
                        PillSelector(items: [PillItem(id: StatsFilter.all, title: "All", icon: "square.grid.2x2.fill"),
                                             PillItem(id: .manga, title: "Manga", icon: "book.closed"),
                                             PillItem(id: .comic, title: "Comics", icon: "text.bubble")],
                                     selection: $filter)
                    }
                    levelCard
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                        tile("clock", "TIME SPENT", Self.duration(stats.totalSeconds))
                        tile("doc.text", "CHAPTERS READ", "\(stats.chaptersRead)")
                        tile("calendar", "DAYS ACTIVE", "\(stats.daysActive)")
                        tile("book", "AVG CHAPTERS", String(format: "%.1f/day", stats.avgChaptersPerDay))
                        tile("flame", "STREAK", "\(stats.currentStreak)d / \(stats.longestStreak)d")
                        tile("star", "XP", "\(xp)")
                    }
                    favoriteCard
                    heatmapCard
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 130)
            }
            .appScreen()
            .mangaDestination()
        }
        .task(id: filter) { stats = (try? await app.db.readingStats(kind: filter.kind)) ?? ReadingStats() }
    }

    private var levelCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(ranks[rankIndex].icon).font(.system(size: 34))
                VStack(alignment: .leading, spacing: 2) {
                    Text(ranks[rankIndex].name.uppercased()).font(.app(20, .medium)).foregroundStyle(Theme.accent)
                    Text("Reader Rank Level").font(.app(15)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Text("\(xp) XP").font(.app(17, .medium)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 16).frame(height: 40).background(Theme.accent.opacity(0.14), in: Capsule())
            }
            HStack {
                Text("Level Progress").font(.app(17)).foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text(String(format: "%.1fh / %.0fh", hours, nextHours)).font(.app(16)).foregroundStyle(Theme.textSecondary)
            }
            ProgressView(value: min(1, hours / nextHours)).tint(Theme.accent).scaleEffect(y: 2.2)
        }
        .padding(22).glassCard(corner: 34)
    }

    private func tile(_ icon: String, _ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12))
                Text(label).font(.app(11, .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(Theme.textSecondary)
            Text(value).font(.app(20, .medium)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).glassCard(corner: 26)
    }

    @ViewBuilder private var favoriteCard: some View {
        if let fav = stats.favorite {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(text: "Favorite Title").foregroundStyle(.white)
                NavigationLink(value: fav.manga) {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) {
                                Image(systemName: "bookmark")
                                Text("FAVORITE • \(Self.duration(fav.seconds)) spent")
                            }
                            .font(.app(14)).foregroundStyle(Theme.textSecondary)
                            Text(fav.manga.title).font(.app(22, .medium)).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                        RemoteImage(url: fav.manga.coverURL, sourceId: fav.manga.key.sourceId).frame(width: 130)
                    }
                    .frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
                    .glassCard(corner: 32)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var heatmapCard: some View {
        let key = DayKey.string(for: selectedDay)
        let secs = stats.secondsByDay[key] ?? 0
        return VStack(alignment: .leading, spacing: 16) {
            Text("Activity Heatmap").font(.app(22, .medium))
            Heatmap(secondsByDay: stats.secondsByDay, selected: $selectedDay)
            HStack {
                Text(selectedDay.formatted(date: .long, time: .omitted)).font(.app(18, .medium))
                Spacer()
                Text(secs == 0 ? "No activity" : "\(Self.duration(secs)) read")
                    .font(.app(16)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(22).glassCard(corner: 34)
    }

    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

struct Heatmap: View {
    let secondsByDay: [String: Int]
    @Binding var selected: Date
    private let weeks = 16
    private let cal = Calendar.current

    private var labels: [String] {
        let symbols = cal.veryShortWeekdaySymbols
        let shift = cal.firstWeekday - 1
        return Array(symbols[shift...] + symbols[..<shift])
    }

    private var start: Date {
        let today = cal.startOfDay(for: .now)
        let weekStart = cal.date(from: cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: today)) ?? today
        return cal.date(byAdding: .day, value: -(weeks - 1) * 7, to: weekStart) ?? weekStart
    }

    private func color(for seconds: Int) -> Color {
        switch seconds {
        case 0: return Color.white.opacity(0.07)
        case ..<600: return Theme.accent.opacity(0.4)
        case ..<1800: return Theme.accent.opacity(0.7)
        default: return Theme.accent
        }
    }

    var body: some View {
        let today = Date()
        HStack(alignment: .top, spacing: 6) {
            VStack(spacing: 6) {
                ForEach(0..<7, id: \.self) { row in
                    Text(labels[row]).font(.app(11)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 14, height: 17)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(0..<weeks, id: \.self) { col in
                        VStack(spacing: 6) {
                            ForEach(0..<7, id: \.self) { row in
                                let date = cal.date(byAdding: .day, value: col * 7 + row, to: start) ?? start
                                if date > today {
                                    Color.clear.frame(width: 17, height: 17)
                                } else {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(color(for: secondsByDay[DayKey.string(for: date)] ?? 0))
                                        .frame(width: 17, height: 17)
                                        .overlay(RoundedRectangle(cornerRadius: 5)
                                            .stroke(cal.isDate(date, inSameDayAs: selected) ? Color.white : .clear, lineWidth: 1.5))
                                        .onTapGesture { selected = date }
                                }
                            }
                        }
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
        }
    }
}
