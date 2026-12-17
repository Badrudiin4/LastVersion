import Foundation
import GRDB
import ReaderCore

public struct LibraryEntry: Hashable, Sendable {
    public var manga: Manga
    public var unreadCount: Int
}

extension AppDatabase {

    // MARK: Series

    /// Insert or refresh a series from source data. Never touches library membership, and a sparse
    /// listing (search result with no author/genres) never erases richer data from a prior details fetch.
    public func upsertManga(_ m: Manga, now: Date = Date()) async throws {
        try await writer.write { db in
            try db.execute(sql: """
                INSERT INTO manga (sourceId,url,title,coverURL,author,artist,summary,rating,genres,status,lastSeenAt)
                VALUES (?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(sourceId,url) DO UPDATE SET
                    title = excluded.title,
                    coverURL = COALESCE(excluded.coverURL, manga.coverURL),
                    author = COALESCE(excluded.author, manga.author),
                    artist = COALESCE(excluded.artist, manga.artist),
                    summary = COALESCE(excluded.summary, manga.summary),
                    rating = COALESCE(excluded.rating, manga.rating),
                    genres = CASE WHEN excluded.genres = '[]' THEN manga.genres ELSE excluded.genres END,
                    status = CASE WHEN excluded.status = 'unknown' THEN manga.status ELSE excluded.status END,
                    lastSeenAt = excluded.lastSeenAt
                """,
                arguments: [m.key.sourceId, m.key.url, m.title, m.coverURL?.absoluteString, m.author,
                            m.artist, m.summary, m.rating, JSONColumn.encode(m.genres),
                            m.status.rawValue, now])
        }
    }

    public func manga(_ key: ItemKey) async throws -> Manga? {
        try await reader.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM manga WHERE sourceId = ? AND url = ?",
                             arguments: [key.sourceId, key.url]).map(Manga.init(row:))
        }
    }

    public func isInLibrary(_ key: ItemKey) async throws -> Bool {
        try await reader.read { db in
            try Bool.fetchOne(db, sql: "SELECT inLibrary FROM manga WHERE sourceId = ? AND url = ?",
                              arguments: [key.sourceId, key.url]) ?? false
        }
    }

    public func setInLibrary(_ key: ItemKey, _ inLibrary: Bool, now: Date = Date()) async throws {
        try await writer.write { db in
            if inLibrary {
                try db.execute(sql: """
                    UPDATE manga SET inLibrary = 1, libraryAddedAt = COALESCE(libraryAddedAt, ?)
                    WHERE sourceId = ? AND url = ?
                    """, arguments: [now, key.sourceId, key.url])
            } else {
                try db.execute(sql: """
                    UPDATE manga SET inLibrary = 0, libraryAddedAt = NULL WHERE sourceId = ? AND url = ?
                    """, arguments: [key.sourceId, key.url])
                try db.execute(sql: """
                    DELETE FROM entryCategory WHERE kind = 'manga' AND sourceId = ? AND url = ?
                    """, arguments: [key.sourceId, key.url])
            }
        }
    }

    // MARK: Chapters

    /// Merge the source's chapter list into the DB.
    /// - Chapters are never deleted when a source stops listing them, so read progress and
    ///   downloads survive sources that prune old chapters.
    /// - Returns keys of chapters seen for the first time. On the very first sync for a series
    ///   it returns [] (everything is "new" then, which is not a useful notification).
    @discardableResult
    public func syncChapters(of mangaKey: ItemKey, with chapters: [Chapter],
                             now: Date = Date()) async throws -> [ItemKey] {
        try await writer.write { db in
            let existing = Set(try String.fetchAll(
                db, sql: "SELECT url FROM chapter WHERE sourceId = ? AND mangaUrl = ?",
                arguments: [mangaKey.sourceId, mangaKey.url]))
            var added: [ItemKey] = []
            for (position, c) in chapters.enumerated() {
                try db.execute(sql: """
                    INSERT INTO chapter (sourceId,url,mangaUrl,name,number,scanlator,dateUpload,position,firstSeenAt)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(sourceId,url) DO UPDATE SET
                        mangaUrl = excluded.mangaUrl, name = excluded.name, number = excluded.number,
                        scanlator = excluded.scanlator,
                        dateUpload = COALESCE(excluded.dateUpload, chapter.dateUpload),
                        position = excluded.position
                    """,
                    arguments: [mangaKey.sourceId, c.key.url, mangaKey.url, c.name, c.number,
                                c.scanlator, c.dateUpload, position, now])
                if !existing.isEmpty && !existing.contains(c.key.url) { added.append(c.key) }
            }
            try db.execute(sql: "UPDATE manga SET lastUpdateCheckAt = ? WHERE sourceId = ? AND url = ?",
                           arguments: [now, mangaKey.sourceId, mangaKey.url])
            return added
        }
    }

    public func chapters(of mangaKey: ItemKey) async throws -> [Chapter] {
        try await reader.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM chapter WHERE sourceId = ? AND mangaUrl = ? ORDER BY position
                """, arguments: [mangaKey.sourceId, mangaKey.url]).map(Chapter.init(row:))
        }
    }

    // MARK: Reading progress

    /// `completed` is sticky: re-reading an earlier page of a finished chapter does not un-finish it.
    /// The first time a chapter becomes completed it also counts toward today's stats.
    /// Callers must skip this entirely in incognito mode.
    public func saveReadingProgress(chapter key: ItemKey, pageIndex: Int, pageCount: Int,
                                    now: Date = Date()) async throws {
        let done = pageCount > 0 && pageIndex >= pageCount - 1
        try await writer.write { db in
            let was = try Bool.fetchOne(db, sql: """
                SELECT completed FROM chapterProgress WHERE sourceId = ? AND chapterUrl = ?
                """, arguments: [key.sourceId, key.url]) ?? false
            try db.execute(sql: """
                INSERT INTO chapterProgress (sourceId,chapterUrl,pageIndex,pageCount,completed,updatedAt)
                VALUES (?,?,?,?,?,?)
                ON CONFLICT(sourceId,chapterUrl) DO UPDATE SET
                    pageIndex = excluded.pageIndex, pageCount = excluded.pageCount,
                    completed = MAX(chapterProgress.completed, excluded.completed),
                    updatedAt = excluded.updatedAt
                """, arguments: [key.sourceId, key.url, pageIndex, pageCount, done, now])
            if done && !was,
               let mangaUrl = try String.fetchOne(db, sql: """
                    SELECT mangaUrl FROM chapter WHERE sourceId = ? AND url = ?
                    """, arguments: [key.sourceId, key.url]) {
                try db.execute(sql: """
                    INSERT INTO readingSession (day,sourceId,mangaUrl,seconds,chaptersCompleted)
                    VALUES (?,?,?,0,1)
                    ON CONFLICT(day,sourceId,mangaUrl) DO UPDATE SET
                        chaptersCompleted = readingSession.chaptersCompleted + 1
                    """, arguments: [DayKey.string(for: now), key.sourceId, mangaUrl])
            }
        }
    }

    public func markUnread(chapter key: ItemKey) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM chapterProgress WHERE sourceId = ? AND chapterUrl = ?",
                           arguments: [key.sourceId, key.url])
        }
    }

    /// (pageIndex, completed) if the chapter has been opened.
    public func readingProgress(chapter key: ItemKey) async throws -> (pageIndex: Int, completed: Bool)? {
        try await reader.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT pageIndex, completed FROM chapterProgress WHERE sourceId = ? AND chapterUrl = ?
                """, arguments: [key.sourceId, key.url]) else { return nil }
            let index: Int = row["pageIndex"]
            let completed: Bool = row["completed"]
            return (pageIndex: index, completed: completed)
        }
    }

    // MARK: Library

    static func libraryEntries(_ db: Database, kind: SourceKind?, categoryId: Int64?) throws -> [LibraryEntry] {
        try Row.fetchAll(db, sql: """
            SELECT m.*, (
                SELECT COUNT(*) FROM chapter c
                LEFT JOIN chapterProgress p ON p.sourceId = c.sourceId AND p.chapterUrl = c.url
                WHERE c.sourceId = m.sourceId AND c.mangaUrl = m.url AND COALESCE(p.completed, 0) = 0
            ) AS unread
            FROM manga m JOIN source s ON s.id = m.sourceId
            WHERE m.inLibrary = 1
              AND (? IS NULL OR s.section = ?)
              AND (? IS NULL OR EXISTS (
                    SELECT 1 FROM entryCategory e
                    WHERE e.categoryId = ? AND e.sourceId = m.sourceId AND e.url = m.url))
            ORDER BY m.title COLLATE NOCASE
            """, arguments: [kind?.rawValue, kind?.rawValue, categoryId, categoryId])
            .map { LibraryEntry(manga: Manga(row: $0), unreadCount: $0["unread"]) }
    }

    public func libraryEntries(kind: SourceKind? = nil, categoryId: Int64? = nil) async throws -> [LibraryEntry] {
        try await reader.read { try Self.libraryEntries($0, kind: kind, categoryId: categoryId) }
    }

    /// Live stream for SwiftUI; re-emits whenever series/chapter/progress/category rows change.
    public func observeLibrary(kind: SourceKind? = nil, categoryId: Int64? = nil)
        -> AsyncValueObservation<[LibraryEntry]> {
        ValueObservation.tracking { try Self.libraryEntries($0, kind: kind, categoryId: categoryId) }
            .values(in: writer)
    }
}
