import Foundation
import GRDB
import ReaderCore

// MARK: - Day keys

/// Local-calendar day identifiers ("2026-12-17"). Strings sort chronologically and avoid timezone drift in SQL.
public enum DayKey {
    public static func string(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    public static func date(from s: String, calendar: Calendar = .current) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}

// MARK: - History

public struct HistoryEntry: Hashable, Sendable {
    public var manga: Manga
    public var chapterKey: ItemKey
    public var chapterName: String
    public var chapterNumber: Double?
    public var pageIndex: Int
    public var pageCount: Int
    public var completed: Bool
    public var readAt: Date
    public var pagesLeft: Int { max(0, pageCount - 1 - pageIndex) }
    public var fraction: Double { pageCount > 1 ? Double(pageIndex) / Double(pageCount - 1) : (completed ? 1 : 0) }
}

// MARK: - Categories, repos

public struct CategorySummary: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var count: Int
}

public struct RepoInfo: Identifiable, Hashable, Sendable {
    public var id: String { url }
    public var url: String
    public var name: String
    /// SHA-256 of the repository's Ed25519 signing key, pinned the first time a signed package is installed.
    public var keyFingerprint: String? = nil

    public init(url: String, name: String, keyFingerprint: String? = nil) {
        self.url = url; self.name = name; self.keyFingerprint = keyFingerprint
    }
}

// MARK: - Stats

public struct FavoriteTitle: Hashable, Sendable {
    public var manga: Manga
    public var seconds: Int
}

public struct ReadingStats: Sendable {
    public var totalSeconds = 0
    public var chaptersRead = 0
    public var daysActive = 0
    public var currentStreak = 0
    public var longestStreak = 0
    public var secondsByDay: [String: Int] = [:]
    public var favorite: FavoriteTitle?
    public var avgChaptersPerDay: Double { daysActive == 0 ? 0 : Double(chaptersRead) / Double(daysActive) }
    public init() {}
}

extension AppDatabase {

    public func readingHistory(kind: SourceKind? = nil, limit: Int = 100) async throws -> [HistoryEntry] {
        try await reader.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT m.*, c.url AS chapterUrl, c.name AS chapterName, c.number AS chapterNumber,
                       p.pageIndex AS pageIndex, p.pageCount AS pageCount,
                       p.completed AS completed, p.updatedAt AS readAt
                FROM chapterProgress p
                JOIN chapter c ON c.sourceId = p.sourceId AND c.url = p.chapterUrl
                JOIN manga m ON m.sourceId = c.sourceId AND m.url = c.mangaUrl
                JOIN source s ON s.id = m.sourceId
                WHERE (? IS NULL OR s.section = ?)
                  AND p.pageCount > 0          -- rows made by bulk "mark read" are not history
                ORDER BY p.updatedAt DESC
                LIMIT ?
                """, arguments: [kind?.rawValue, kind?.rawValue, limit * 4])
            var seen = Set<ItemKey>()
            var out: [HistoryEntry] = []
            for row in rows {
                let manga = Manga(row: row)
                guard seen.insert(manga.key).inserted else { continue }   // newest chapter per series only
                let sourceId: String = row["sourceId"]
                let chapterUrl: String = row["chapterUrl"]
                out.append(HistoryEntry(
                    manga: manga,
                    chapterKey: ItemKey(sourceId: sourceId, url: chapterUrl),
                    chapterName: row["chapterName"], chapterNumber: row["chapterNumber"],
                    pageIndex: row["pageIndex"], pageCount: row["pageCount"],
                    completed: row["completed"], readAt: row["readAt"]))
                if out.count == limit { break }
            }
            return out
        }
    }

    // MARK: Reading time

    /// Adds foreground reading time to today's stats. Callers must skip this in incognito mode.
    public func addReadingTime(manga key: ItemKey, seconds: Int, now: Date = Date()) async throws {
        guard seconds > 0 else { return }
        try await writer.write { db in
            try db.execute(sql: """
                INSERT INTO readingSession (day,sourceId,mangaUrl,seconds,chaptersCompleted)
                VALUES (?,?,?,?,0)
                ON CONFLICT(day,sourceId,mangaUrl) DO UPDATE SET
                    seconds = readingSession.seconds + excluded.seconds
                """, arguments: [DayKey.string(for: now), key.sourceId, key.url, seconds])
        }
    }

    public func readingStats(kind: SourceKind? = nil, today: Date = Date(),
                             calendar: Calendar = .current) async throws -> ReadingStats {
        let rows: [(day: String, source: String, url: String, seconds: Int, chapters: Int)] =
            try await reader.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT r.day, r.sourceId, r.mangaUrl, r.seconds, r.chaptersCompleted
                    FROM readingSession r JOIN source s ON s.id = r.sourceId
                    WHERE (? IS NULL OR s.section = ?)
                    """, arguments: [kind?.rawValue, kind?.rawValue]).map {
                    (day: $0["day"], source: $0["sourceId"], url: $0["mangaUrl"],
                     seconds: $0["seconds"], chapters: $0["chaptersCompleted"])
                }
            }
        var stats = ReadingStats()
        var perSeries: [ItemKey: Int] = [:]
        for r in rows {
            stats.totalSeconds += r.seconds
            stats.chaptersRead += r.chapters
            stats.secondsByDay[r.day, default: 0] += r.seconds
            perSeries[ItemKey(sourceId: r.source, url: r.url), default: 0] += r.seconds
        }
        let activeDays = Set(rows.filter { $0.seconds > 0 || $0.chapters > 0 }.map(\.day))
        stats.daysActive = activeDays.count
        let streaks = Self.streaks(days: activeDays, today: today, calendar: calendar)
        stats.currentStreak = streaks.current
        stats.longestStreak = streaks.longest
        if let top = perSeries.max(by: { $0.value < $1.value }), top.value > 0,
           let manga = try await manga(top.key) {
            stats.favorite = FavoriteTitle(manga: manga, seconds: top.value)
        }
        return stats
    }

    /// Current streak counts back from today, or from yesterday if today has no activity yet.
    static func streaks(days: Set<String>, today: Date, calendar: Calendar) -> (current: Int, longest: Int) {
        func prior(_ d: Date) -> Date { calendar.date(byAdding: .day, value: -1, to: d) ?? d }
        var current = 0
        var cursor = today
        if !days.contains(DayKey.string(for: cursor, calendar: calendar)) { cursor = prior(cursor) }
        while days.contains(DayKey.string(for: cursor, calendar: calendar)) {
            current += 1
            cursor = prior(cursor)
        }
        var longest = 0, run = 0
        var previous: Date?
        for d in days.compactMap({ DayKey.date(from: $0, calendar: calendar) }).sorted() {
            if let p = previous, calendar.dateComponents([.day], from: p, to: d).day == 1 { run += 1 } else { run = 1 }
            longest = max(longest, run)
            previous = d
        }
        return (current, longest)
    }

    // MARK: Categories

    public func categories(kind: SourceKind? = nil) async throws -> [CategorySummary] {
        try await reader.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.id, c.name, (
                    SELECT COUNT(*) FROM entryCategory e JOIN source s ON s.id = e.sourceId
                    WHERE e.categoryId = c.id AND (? IS NULL OR s.section = ?)
                ) AS n
                FROM category c ORDER BY c.position, c.id
                """, arguments: [kind?.rawValue, kind?.rawValue]).map {
                CategorySummary(id: $0["id"], name: $0["name"], count: $0["n"])
            }
        }
    }

    @discardableResult
    public func createCategory(name: String) async throws -> Int64 {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await writer.write { db in
            try db.execute(sql: """
                INSERT INTO category (name, position)
                VALUES (?, (SELECT COALESCE(MAX(position), -1) + 1 FROM category))
                """, arguments: [trimmed])
            return db.lastInsertedRowID
        }
    }

    public func setCategories(of key: ItemKey, to ids: [Int64]) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM entryCategory WHERE kind = 'manga' AND sourceId = ? AND url = ?",
                           arguments: [key.sourceId, key.url])
            for id in ids {
                try db.execute(sql: "INSERT INTO entryCategory (categoryId,kind,sourceId,url) VALUES (?,?,?,?)",
                               arguments: [id, "manga", key.sourceId, key.url])
            }
        }
    }

    // MARK: Repositories

    public func addRepo(url: String, name: String, now: Date = Date()) async throws {
        try await writer.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO repo (url,name,addedAt) VALUES (?,?,?)",
                           arguments: [url, name, now])
        }
    }

    public func repos() async throws -> [RepoInfo] {
        try await reader.read { db in
            try Row.fetchAll(db, sql: "SELECT url, name, trustedKeyFingerprint FROM repo ORDER BY addedAt").map {
                RepoInfo(url: $0["url"], name: $0["name"], keyFingerprint: $0["trustedKeyFingerprint"])
            }
        }
    }

    public func removeRepo(url: String) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM repo WHERE url = ?", arguments: [url])
        }
    }
}
