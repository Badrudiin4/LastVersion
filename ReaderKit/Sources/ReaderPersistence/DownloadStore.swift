import Foundation
import GRDB
import ReaderCore

public struct DownloadRow: Identifiable, Hashable, Sendable {
    public var key: ItemKey                 // the chapter
    public var mangaUrl: String
    public var mangaTitle: String
    public var coverURL: URL?
    public var chapterName: String
    public var state: DownloadState
    public var pagesTotal: Int
    public var pagesDone: Int
    public var bytes: Int
    public var relativePath: String?
    public var id: ItemKey { key }
    public var fraction: Double { pagesTotal > 0 ? Double(pagesDone) / Double(pagesTotal) : 0 }
}

extension AppDatabase {

    static func downloadRows(_ db: Database) throws -> [DownloadRow] {
        try Row.fetchAll(db, sql: """
            SELECT d.sourceId, d.itemUrl, d.state, d.pagesTotal, d.pagesDone, d.bytes, d.relativePath,
                   c.name AS chapterName, c.mangaUrl AS mangaUrl, m.title AS mangaTitle, m.coverURL AS coverURL
            FROM download d
            JOIN chapter c ON c.sourceId = d.sourceId AND c.url = d.itemUrl
            JOIN manga m ON m.sourceId = c.sourceId AND m.url = c.mangaUrl
            WHERE d.kind = 'chapter'
            ORDER BY CASE d.state WHEN 'running' THEN 0 WHEN 'queued' THEN 1 WHEN 'failed' THEN 2 ELSE 3 END,
                     d.updatedAt DESC
            """).compactMap { row in
            let stateRaw: String = row["state"]
            guard let state = DownloadState(rawValue: stateRaw) else { return nil }
            let cover: String? = row["coverURL"]
            return DownloadRow(
                key: ItemKey(sourceId: row["sourceId"], url: row["itemUrl"]), mangaUrl: row["mangaUrl"],
                mangaTitle: row["mangaTitle"], coverURL: cover.flatMap { URL(string: $0) },
                chapterName: row["chapterName"], state: state, pagesTotal: row["pagesTotal"],
                pagesDone: row["pagesDone"], bytes: row["bytes"], relativePath: row["relativePath"])
        }
    }

    public func downloadRows() async throws -> [DownloadRow] {
        try await reader.read { try Self.downloadRows($0) }
    }

    public func observeDownloads() -> AsyncValueObservation<[DownloadRow]> {
        ValueObservation.tracking { try Self.downloadRows($0) }.values(in: writer)
    }

    public func queuedDownloadSources() async throws -> [SourceID] {
        try await reader.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT sourceId FROM download WHERE kind = 'chapter' AND state = 'queued'")
        }
    }

    /// Atomically turns the oldest queued chapter of a source into a running one.
    public func claimNextDownload(sourceId: SourceID, now: Date = Date()) async throws -> ItemKey? {
        try await writer.write { db in
            guard let url = try String.fetchOne(db, sql: """
                SELECT itemUrl FROM download
                WHERE sourceId = ? AND kind = 'chapter' AND state = 'queued'
                ORDER BY createdAt LIMIT 1
                """, arguments: [sourceId]) else { return nil }
            try db.execute(sql: """
                UPDATE download SET state = 'running', updatedAt = ?
                WHERE sourceId = ? AND kind = 'chapter' AND itemUrl = ?
                """, arguments: [now, sourceId, url])
            return ItemKey(sourceId: sourceId, url: url)
        }
    }

    public func updateDownload(_ key: ItemKey, state: DownloadState? = nil, total: Int? = nil, done: Int? = nil,
                               bytes: Int? = nil, path: String? = nil, now: Date = Date()) async throws {
        try await writer.write { db in
            try db.execute(sql: """
                UPDATE download SET
                    state = COALESCE(?, state), pagesTotal = COALESCE(?, pagesTotal),
                    pagesDone = COALESCE(?, pagesDone), bytes = COALESCE(?, bytes),
                    relativePath = COALESCE(?, relativePath), updatedAt = ?
                WHERE sourceId = ? AND kind = 'chapter' AND itemUrl = ?
                """, arguments: [state?.rawValue, total, done, bytes, path, now, key.sourceId, key.url])
        }
    }

    public func downloadInfo(_ key: ItemKey) async throws -> (state: DownloadState, path: String?)? {
        try await reader.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT state, relativePath FROM download WHERE sourceId = ? AND kind = 'chapter' AND itemUrl = ?
                """, arguments: [key.sourceId, key.url]) else { return nil }
            let raw: String = row["state"]
            guard let state = DownloadState(rawValue: raw) else { return nil }
            return (state: state, path: row["relativePath"])
        }
    }

    /// Paths of rows about to be removed (so their files can be deleted first).
    public func downloadPaths(_ keys: [ItemKey]) async throws -> [String] {
        try await reader.read { db in
            var out: [String] = []
            for key in keys {
                if let p = try String.fetchOne(db, sql: """
                    SELECT relativePath FROM download WHERE sourceId = ? AND kind = 'chapter' AND itemUrl = ?
                    """, arguments: [key.sourceId, key.url]) { out.append(p) }
            }
            return out
        }
    }

    public func downloadPaths(sourceId: SourceID) async throws -> [String] {
        try await reader.read { db in
            try String.fetchAll(db, sql: "SELECT relativePath FROM download WHERE sourceId = ? AND relativePath IS NOT NULL",
                                arguments: [sourceId])
        }
    }

    public func removeDownloadRows(_ keys: [ItemKey]) async throws {
        try await writer.write { db in
            for key in keys {
                try db.execute(sql: "DELETE FROM download WHERE sourceId = ? AND kind = 'chapter' AND itemUrl = ?",
                               arguments: [key.sourceId, key.url])
            }
        }
    }

    /// Anything left "running" by a killed app goes back to the queue.
    public func resetStuckDownloads() async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE download SET state = 'queued' WHERE state = 'running'")
        }
    }

    public func retryFailedDownloads(_ keys: [ItemKey]? = nil) async throws {
        try await writer.write { db in
            if let keys {
                for key in keys {
                    try db.execute(sql: """
                        UPDATE download SET state = 'queued' WHERE state = 'failed'
                        AND sourceId = ? AND kind = 'chapter' AND itemUrl = ?
                        """, arguments: [key.sourceId, key.url])
                }
            } else {
                try db.execute(sql: "UPDATE download SET state = 'queued' WHERE state = 'failed'")
            }
        }
    }

    public func downloadedBytes() async throws -> Int {
        try await reader.read { db in
            try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(bytes), 0) FROM download WHERE state = 'done'") ?? 0
        }
    }

    /// Fully downloaded chapters the user has already finished, oldest first: what storage cleanup may remove.
    public func readDownloads() async throws -> [(key: ItemKey, bytes: Int)] {
        try await reader.read { db in
            try Row.fetchAll(db, sql: """
                SELECT d.sourceId, d.itemUrl, d.bytes FROM download d
                JOIN chapterProgress p ON p.sourceId = d.sourceId AND p.chapterUrl = d.itemUrl
                WHERE d.kind = 'chapter' AND d.state = 'done' AND p.completed = 1
                ORDER BY d.updatedAt
                """).map { (key: ItemKey(sourceId: $0["sourceId"], url: $0["itemUrl"]), bytes: $0["bytes"]) }
        }
    }

    public func hasActiveDownloads() async throws -> Bool {
        try await reader.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM download WHERE state IN ('queued','running')") ?? 0) > 0
        }
    }
}
