import Foundation
import GRDB
import ReaderCore

public struct InstalledSource: Hashable, Sendable, Identifiable {
    public var manifest: SourceManifest
    public var packageSHA256: String
    public var repoURL: String?
    public var enabled: Bool
    /// Library section this source's series are filed under. Starts as `manifest.kind`; the user may change it.
    public var section: SourceKind
    public var grantedPermissions: Set<ExtensionPermission>

    public var id: String { manifest.id }
    public var needsPermissionReview: Bool { !Set(manifest.permissions).isSubset(of: grantedPermissions) }
    public var policy: PermissionPolicy { PermissionPolicy(manifest: manifest, granted: grantedPermissions) }
}

public enum SourceStoreError: Error, Equatable {
    case invalidManifest([String])
    case permissionsNotGranted
    case unknownSource
}

extension AppDatabase {
    /// Installs or updates a source package record.
    /// - Invalid manifests are rejected.
    /// - New installs are ALWAYS disabled with nothing granted ("no auto-enable").
    /// - An update keeps `enabled` and the user's grants only if both the declared domains and the
    ///   requested permissions are unchanged; any change disables the source and clears grants so the
    ///   user must re-approve. The user's chosen library section is never overwritten.
    public func installSource(_ manifest: SourceManifest, packageSHA256: String,
                              repoURL: String? = nil, now: Date = Date()) async throws {
        let issues = manifest.validate()
        guard issues.isEmpty else { throw SourceStoreError.invalidManifest(issues) }
        let domainsJSON = JSONColumn.encode(manifest.domains)
        let permissionsJSON = JSONColumn.encode(manifest.permissions.map(\.rawValue).sorted())
        let manifestJSON = String(data: try JSONEncoder().encode(manifest), encoding: .utf8) ?? "{}"
        try await writer.write { db in
            try db.execute(sql: """
                INSERT INTO source (id,name,lang,kind,section,version,domains,permissions,manifestJSON,
                                    packageSHA256,repoURL,enabled,grantedPermissions,installedAt,updatedAt)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,0,'[]',?,?)
                ON CONFLICT(id) DO UPDATE SET
                    name=excluded.name, lang=excluded.lang, kind=excluded.kind, version=excluded.version,
                    manifestJSON=excluded.manifestJSON, packageSHA256=excluded.packageSHA256,
                    repoURL=excluded.repoURL, updatedAt=excluded.updatedAt,
                    enabled = CASE WHEN source.domains = excluded.domains
                                    AND source.permissions = excluded.permissions
                               THEN source.enabled ELSE 0 END,
                    grantedPermissions = CASE WHEN source.permissions = excluded.permissions
                                         THEN source.grantedPermissions ELSE '[]' END,
                    domains = excluded.domains,
                    permissions = excluded.permissions
                """,
                arguments: [manifest.id, manifest.name, manifest.lang, manifest.kind.rawValue,
                            manifest.kind.rawValue, manifest.version, domainsJSON, permissionsJSON,
                            manifestJSON, packageSHA256, repoURL, now, now])
        }
    }

    /// Records the user's approval. Only permissions the manifest actually requests can be granted.
    public func grantPermissions(_ id: SourceID, _ permissions: Set<ExtensionPermission>) async throws {
        try await writer.write { db in
            guard let manifest = try Self.manifest(of: id, db) else { throw SourceStoreError.unknownSource }
            let granted = permissions.intersection(manifest.permissions)
            try db.execute(sql: "UPDATE source SET grantedPermissions = ? WHERE id = ?",
                           arguments: [JSONColumn.encode(granted.map(\.rawValue).sorted()), id])
        }
    }

    /// Clears approvals and disables the source.
    public func revokePermissions(_ id: SourceID) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE source SET grantedPermissions = '[]', enabled = 0 WHERE id = ?",
                           arguments: [id])
        }
    }

    /// Enabling requires every requested permission to be granted first.
    public func setSourceEnabled(_ id: SourceID, _ enabled: Bool) async throws {
        try await writer.write { db in
            if enabled {
                guard let manifest = try Self.manifest(of: id, db) else { throw SourceStoreError.unknownSource }
                let grantedJSON = try String.fetchOne(db, sql: "SELECT grantedPermissions FROM source WHERE id = ?",
                                                     arguments: [id]) ?? "[]"
                let granted = Set(JSONColumn.decode(grantedJSON).compactMap(ExtensionPermission.init(rawValue:)))
                guard Set(manifest.permissions).isSubset(of: granted) else {
                    throw SourceStoreError.permissionsNotGranted
                }
            }
            try db.execute(sql: "UPDATE source SET enabled = ? WHERE id = ?", arguments: [enabled, id])
        }
    }

    /// Moves a source to another library section (e.g. file a comics site under Comics).
    public func setSourceSection(_ id: SourceID, _ section: SourceKind) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE source SET section = ? WHERE id = ?", arguments: [section.rawValue, id])
        }
    }

    public func sourceSection(_ id: SourceID) async throws -> SourceKind? {
        try await reader.read { db in
            try String.fetchOne(db, sql: "SELECT section FROM source WHERE id = ?", arguments: [id])
                .flatMap(SourceKind.init(rawValue:))
        }
    }

    /// Cascades to series, chapters, progress, downloads rows. Delete files on disk first.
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
                let sectionRaw: String = row["section"]
                let grantedJSON: String = row["grantedPermissions"]
                return InstalledSource(
                    manifest: manifest, packageSHA256: row["packageSHA256"], repoURL: row["repoURL"],
                    enabled: row["enabled"], section: SourceKind(rawValue: sectionRaw) ?? manifest.kind,
                    grantedPermissions: Set(JSONColumn.decode(grantedJSON).compactMap(ExtensionPermission.init(rawValue:))))
            }
        }
    }

    static func manifest(of id: SourceID, _ db: Database) throws -> SourceManifest? {
        guard let json = try String.fetchOne(db, sql: "SELECT manifestJSON FROM source WHERE id = ?", arguments: [id])
        else { return nil }
        return try? JSONDecoder().decode(SourceManifest.self, from: Data(json.utf8))
    }
}
