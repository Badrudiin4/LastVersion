import Foundation
import GRDB

extension AppDatabase {
    public func repoKeyFingerprint(_ url: String) async throws -> String? {
        try await reader.read { db in
            try String.fetchOne(db, sql: "SELECT trustedKeyFingerprint FROM repo WHERE url = ?", arguments: [url])
        }
    }

    public func setRepoKeyFingerprint(_ url: String, _ fingerprint: String) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE repo SET trustedKeyFingerprint = ? WHERE url = ?", arguments: [fingerprint, url])
        }
    }

    /// Records a successful index fetch and adopts the name the repository gives itself.
    public func touchRepo(_ url: String, name: String?, now: Date = Date()) async throws {
        try await writer.write { db in
            if let name, !name.isEmpty {
                try db.execute(sql: "UPDATE repo SET name = ?, lastFetchedAt = ? WHERE url = ?", arguments: [name, now, url])
            } else {
                try db.execute(sql: "UPDATE repo SET lastFetchedAt = ? WHERE url = ?", arguments: [now, url])
            }
        }
    }
}
