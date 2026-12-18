import Foundation
import CryptoKit
import ReaderCore
import ReaderPersistence

public struct IndexEntry: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var lang: String
    public var version: Int
    public var kind: SourceKind
    public var types: [ExtensionType]?
    public var permissions: [ExtensionPermission]?
    public var domains: [String]?
    public var author: String?
    /// URL of the package file, absolute or relative to the index.
    public var package: String
    /// SHA-256 (hex) of the package file's exact bytes.
    public var sha256: String
    /// Base64 Ed25519 signature over the package file's bytes (needs the index's `signingKey`).
    public var signature: String?
}

public struct RepoIndex: Codable, Sendable {
    public var name: String
    /// "ed25519:<base64 raw public key>"
    public var signingKey: String?
    public var extensions: [IndexEntry]
}

public struct RepoListing: Sendable, Identifiable {
    public var repo: RepoInfo
    public var index: RepoIndex?
    public var error: String?
    public var id: String { repo.url }
}

public struct InstallOutcome: Sendable { public var signed: Bool }

public enum RepoError: Error, LocalizedError, Equatable {
    case notHTTPS, http(Int), badIndex(String), badPackage(String), hashMismatch
    case signatureInvalid, keyChanged, manifestMismatch, downgrade(installed: Int, offered: Int)

    public var errorDescription: String? {
        switch self {
        case .notHTTPS: return "Repository and package URLs must use https."
        case .http(let code): return "The server answered HTTP \(code)."
        case .badIndex(let why): return "The repository index could not be read. \(why)"
        case .badPackage(let why): return "The package is not valid. \(why)"
        case .hashMismatch: return "The downloaded package does not match the repository's checksum. Nothing was installed."
        case .signatureInvalid: return "The package signature is missing or invalid. Nothing was installed."
        case .keyChanged: return "This repository is now signed with a different key than before. Nothing was installed."
        case .manifestMismatch: return "The package does not match the index entry (id or version). Nothing was installed."
        case .downgrade(let installed, let offered): return "Version \(offered) is older than the installed version \(installed)."
        }
    }
}

public final class RepoService: @unchecked Sendable {
    private let db: AppDatabase
    private let files: ExtensionFiles
    private let http: HTTPClient

    public init(db: AppDatabase, files: ExtensionFiles, http: HTTPClient) {
        self.db = db; self.files = files; self.http = http
    }

    // MARK: Index

    public func fetchIndex(_ repo: RepoInfo) async throws -> RepoIndex {
        guard let url = URL(string: repo.url), url.scheme == "https" else { throw RepoError.notHTTPS }
        let result = try await http.send(HTTPRequestSpec(url: url), allowedHost: { _ in true }, maxBytes: 1_000_000)
        guard (200..<300).contains(result.status) else { throw RepoError.http(result.status) }
        do {
            let index = try JSONDecoder().decode(RepoIndex.self, from: result.data)
            try? await db.touchRepo(repo.url, name: index.name)
            return index
        } catch {
            throw RepoError.badIndex(error.localizedDescription)
        }
    }

    /// Every saved repository's index, fetched in parallel. One broken repository never hides the others.
    public func listings() async -> [RepoListing] {
        guard let repos = try? await db.repos() else { return [] }
        return await withTaskGroup(of: RepoListing.self) { group in
            for repo in repos {
                group.addTask {
                    do { return RepoListing(repo: repo, index: try await self.fetchIndex(repo), error: nil) }
                    catch { return RepoListing(repo: repo, index: nil, error: error.localizedDescription) }
                }
            }
            var out: [RepoListing] = []
            for await listing in group { out.append(listing) }
            return out.sorted { $0.repo.name < $1.repo.name }
        }
    }

    // MARK: Install

    /// Download, verify, validate, then install. The source is left DISABLED with nothing granted.
    /// Order matters: hash, then signature, then manifest checks, and only then does anything touch disk.
    @discardableResult
    public func install(_ entry: IndexEntry, from repo: RepoInfo, signingKey: String?) async throws -> InstallOutcome {
        guard let indexURL = URL(string: repo.url), indexURL.scheme == "https",
              let packageURL = URL(string: entry.package, relativeTo: indexURL)?.absoluteURL,
              packageURL.scheme == "https" else { throw RepoError.notHTTPS }

        let download = try await http.send(HTTPRequestSpec(url: packageURL), allowedHost: { _ in true }, maxBytes: 2_000_000)
        guard (200..<300).contains(download.status) else { throw RepoError.http(download.status) }
        let data = download.data

        let hash = Hashing.sha256Hex(data)
        guard hash == entry.sha256.lowercased() else { throw RepoError.hashMismatch }

        var signed = false
        if let key = signingKey {
            let keyBytes = try Self.keyBytes(key)
            let fingerprint = Hashing.sha256Hex(keyBytes)
            if let pinned = try await db.repoKeyFingerprint(repo.url), pinned != fingerprint { throw RepoError.keyChanged }
            guard let signature = entry.signature, let sigData = Data(base64Encoded: signature),
                  let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes),
                  publicKey.isValidSignature(sigData, for: data) else { throw RepoError.signatureInvalid }
            if try await db.repoKeyFingerprint(repo.url) == nil { try await db.setRepoKeyFingerprint(repo.url, fingerprint) }
            signed = true
        }

        let package: ExtensionPackage
        do { package = try JSONDecoder().decode(ExtensionPackage.self, from: data) }
        catch { throw RepoError.badPackage("Expected { manifest, script }. (\(error.localizedDescription))") }
        guard package.manifest.id == entry.id, package.manifest.version == entry.version else { throw RepoError.manifestMismatch }
        guard !package.script.isEmpty, package.script.utf8.count <= 1_000_000 else {
            throw RepoError.badPackage("The script is empty or larger than 1 MB.")
        }
        let issues = package.manifest.validate()
        guard issues.isEmpty else { throw SourceStoreError.invalidManifest(issues) }

        if let installed = try await db.installedSources().first(where: { $0.id == entry.id }),
           entry.version < installed.manifest.version {
            throw RepoError.downgrade(installed: installed.manifest.version, offered: entry.version)
        }

        try files.stage(data, id: entry.id)
        do {
            try await db.installSource(package.manifest, packageSHA256: hash, repoURL: repo.url)
        } catch {
            files.discardStaged(id: entry.id)
            throw error
        }
        try files.commit(id: entry.id)
        return InstallOutcome(signed: signed)
    }

    public func uninstall(_ id: SourceID) async throws {
        try await db.removeSource(id)
        files.remove(id)
    }

    private static func keyBytes(_ key: String) throws -> Data {
        let prefix = "ed25519:"
        guard key.hasPrefix(prefix), let data = Data(base64Encoded: String(key.dropFirst(prefix.count))), data.count == 32
        else { throw RepoError.signatureInvalid }
        return data
    }
}
