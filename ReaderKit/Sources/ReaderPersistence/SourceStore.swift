import Foundation
import GRDB
import ReaderCore

public struct InstalledSource: Hashable, Sendable {
    public var manifest: SourceManifest
    public var packageSHA256: String
    public var repoURL: String?
    public var enabled: Bool
}

extension AppDatabase {
    /// Installs or updates a source package record.
    /// - New installs are ALWAYS disabled ("no auto-enable").
    /// - An update keeps `enabled` only if the declared network domains are unchanged;
    ///   a changed domain list silently re-disables the source so the user must re-approve it.
    public func installSource(_ manifest: SourceManifest, packageSHA256: String,
                              repoURL: String? = nil, now: Date = Date()) async throws {
        let domainsJSON = JSONColumn.encode(manifest.domains)
        let manifestJSON = String(data: try JSONEncoder().encode(manifest), encoding: .utf8) ?? "{}"
        try await writer.write { db in
            try db.execute(sql: """
                INSERT INTO source (id,name,lang,kind,version,domains,manifestJSON,packageSHA256,repoURL,enabled,installedAt,updatedAt)
                VALUES (?,?,?,?,?,?,?,?,?,0,?,?)
                ON CONFLICT(id) DO UPDATE SET
                    name=excluded.name, lang=excluded.lang, kind=excluded.kind, version=excluded.version,
                    manifestJSON=excluded.manifestJSON, packageSHA256=excluded.packageSHA256,
                    repoURL=excluded.repoURL, updatedAt=excluded.updatedAt,
                    enabled = CASE WHEN source.domains = excluded.domains THEN source.enabled ELSE 0 END,
                    domains = excluded.domains
                """,
                arguments: [manifest.id, manifest.name, manifest.lang, manifest.kind.rawValue,
                            manifest.version, domainsJSON, manifestJSON, packageSHA256,
                            repoURL, now, now])
        }
    }

    public func setSourceEnabled(_ id: SourceID, _ enabled: Bool) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE source SET enabled = ? WHERE id = ?", arguments: [enabled, id])
        }
    }

    /// Cascades to manga, chapters, progress, downloads rows. Delete files on disk first.
    public func removeSource(_ id: SourceID) async throws {
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM entryCategory WHERE sourceId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM source WHERE id = ?", arguments: [id])
        }
    }

    public func installedSources() async throws -> [InstalledSource] {
        try await reader.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM source ORDER BY name COLLATE NOCASE").compactMap { row in
                let json: String = row["manifestJSON"]
                guard let manifest = try? JSONDecoder().decode(SourceManifest.self, from: Data(json.utf8))
                else { return nil }
                return InstalledSource(manifest: manifest, packageSHA256: row["packageSHA256"],
                                       repoURL: row["repoURL"], enabled: row["enabled"])
            }
        }
    }
}
