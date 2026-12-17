import Foundation
import GRDB
import ReaderCore

extension AppDatabase {

    /// Chapters with read and download state, in the order the source returned them.
    public func chapterRows(of mangaKey: ItemKey) async throws -> [ChapterRow] {
        try await reader.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.*, p.pageIndex AS pIndex, p.completed AS pDone, d.state AS dState
                FROM chapter c
                LEFT JOIN chapterProgress p ON p.sourceId = c.sourceId AND p.chapterUrl = c.url
                LEFT JOIN download d ON d.sourceId = c.sourceId AND d.kind = 'chapter' AND d.itemUrl = c.url
                WHERE c.sourceId = ? AND c.mangaUrl = ?
                ORDER BY c.position
                """, arguments: [mangaKey.sourceId, mangaKey.url]).map { row in
                let done: Bool? = row["pDone"]
                let page: Int? = row["pIndex"]
                let state: String? = row["dState"]
                return ChapterRow(chapter: Chapter(row: row), position: row["position"],
                                  isRead: done ?? false, lastPage: page,
                                  downloadState: state.flatMap(DownloadState.init(rawValue:)))
            }
        }
    }

    /// Bulk read/unread. "Read" keeps any existing page position; rows created here have pageCount 0,
    /// which keeps them out of History and out of reading stats.
    public func markChapters(_ keys: [ItemKey], read: Bool, now: Date = Date()) async throws {
        guard !keys.isEmpty else { return }
        try await writer.write { db in
            for key in keys {
                if read {
                    try db.execute(sql: """
                        INSERT INTO chapterProgress (sourceId,chapterUrl,pageIndex,pageCount,completed,updatedAt)
                        VALUES (?,?,0,0,1,?)
                        ON CONFLICT(sourceId,chapterUrl) DO UPDATE SET completed = 1
                        """, arguments: [key.sourceId, key.url, now])
                } else {
                    try db.execute(sql: "DELETE FROM chapterProgress WHERE sourceId = ? AND chapterUrl = ?",
                                   arguments: [key.sourceId, key.url])
                }
            }
        }
    }

    /// Queues chapters for download. The DownloadManager (Phase 3) picks queued rows up.
    public func enqueueDownloads(_ keys: [ItemKey], now: Date = Date()) async throws {
        guard !keys.isEmpty else { return }
        try await writer.write { db in
            for key in keys {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO download (sourceId,itemUrl,kind,state,createdAt,updatedAt)
                    VALUES (?,?,'chapter','queued',?,?)
                    """, arguments: [key.sourceId, key.url, now, now])
            }
        }
    }

    // MARK: Per-series reader settings

    public func readerOverride(for key: ItemKey) async throws -> ReaderSettings? {
        try await reader.read { db in
            guard let json = try String.fetchOne(db, sql: """
                SELECT json FROM readerPreference WHERE sourceId = ? AND mangaUrl = ?
                """, arguments: [key.sourceId, key.url]) else { return nil }
            return try? JSONDecoder().decode(ReaderSettings.self, from: Data(json.utf8))
        }
    }

    /// Pass nil to remove the override and fall back to the section default.
    public func setReaderOverride(_ settings: ReaderSettings?, for key: ItemKey, now: Date = Date()) async throws {
        try await writer.write { db in
            guard let settings else {
                try db.execute(sql: "DELETE FROM readerPreference WHERE sourceId = ? AND mangaUrl = ?",
                               arguments: [key.sourceId, key.url])
                return
            }
            let json = String(data: try JSONEncoder().encode(settings), encoding: .utf8) ?? "{}"
            try db.execute(sql: """
                INSERT INTO readerPreference (sourceId,mangaUrl,json,updatedAt) VALUES (?,?,?,?)
                ON CONFLICT(sourceId,mangaUrl) DO UPDATE SET json = excluded.json, updatedAt = excluded.updatedAt
                """, arguments: [key.sourceId, key.url, json, now])
        }
    }
}
