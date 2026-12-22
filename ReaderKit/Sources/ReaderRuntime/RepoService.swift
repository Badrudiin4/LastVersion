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
    /// SHA-256 (hex) of the package file's exact bytes. Absent for third-party formats that publish none.
    public var sha256: String?
    /// Base64 Ed25519 signature over the package file's bytes (needs the index's `signingKey`).
    public var signature: String?
    /// nil = this app's own format.
    public var engine: SourceEngine? = nil
    public var notes: String? = nil
    public var homepage: String? = nil
    /// The source's own identifier inside its bundle (Paperback `Sources[<id>]`).
    public var sourceKey: String? = nil
    public var adult: Bool? = nil
    /// The source's site shows a browser check, so the person has to verify access before it can load.
    public var needsVerification: Bool? = nil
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
    case unsupportedFormat(String), packageNotFound(tried: Int)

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
        case .unsupportedFormat(let what):
            return "This is a \(what) repository, which this app cannot run. Paperback 0.8 repositories work: look for the repository's 0.8 folder and add that instead."
        case .packageNotFound(let tried):
            return "The source's file was not found in the repository (tried \(tried) location\(tried == 1 ? "" : "s")). The repository may use a different layout or Paperback version."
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
        let index: RepoIndex
        if let own = try? JSONDecoder().decode(RepoIndex.self, from: result.data) {
            index = own
        } else if let versioning = try? JSONDecoder().decode(PaperbackVersioning.self, from: result.data) {
            if versioning.isNineFormat { throw RepoError.unsupportedFormat("Paperback 0.9") }
            index = Self.adapt(versioning, repoURL: url)
        } else {
            throw RepoError.badIndex("Not a recognised repository index.")
        }
        try? await db.touchRepo(repo.url, name: index.name)
        return index
    }

    // MARK: Paperback-format repositories (`versioning.json`)

    private struct PaperbackVersioning: Decodable {
        struct Tag: Decodable { var text: String }
        struct Entry: Decodable {
            var id: String
            var name: String
            var version: String?
            var author: String?
            var contentRating: String?
            var websiteBaseURL: String?
            var tags: [Tag]?
            /// 0.8: bit flags of what the source does (16 = needs Cloudflare bypass).
            var intents: Int?
            /// 0.9 only: replaces `intents`.
            var capabilities: Int?
        }
        struct Built: Decodable { var toolchain: String? }
        var sources: [Entry]
        /// Both 0.8 and 0.9 repositories say what built them (`0.8.7`, `1.0.0-alpha.53`); 0.6 ones do not.
        var builtWith: Built?

        /// Paperback 0.9 uses a different extension API than the 0.5-0.8 one this app runs. Its entries have
        /// `capabilities` where older ones have `intents`, and it is built by the 1.x toolchain.
        var isNineFormat: Bool {
            if sources.contains(where: { $0.intents == nil && $0.capabilities != nil }) { return true }
            guard let toolchain = builtWith?.toolchain else { return false }
            return toolchain.hasPrefix("1.") || toolchain.hasPrefix("0.9")
        }
    }

    /// `SourceIntents.CLOUDFLARE_BYPASS_REQUIRED` in Paperback 0.8.
    private static let cloudflareIntent = 16

    /// 0.8 entries say so with an intent bit; 0.5/0.6 ones with a "Cloudflare" tag.
    private static func needsVerification(_ entry: PaperbackVersioning.Entry) -> Bool {
        if ((entry.intents ?? 0) & cloudflareIntent) != 0 { return true }
        return (entry.tags ?? []).contains { $0.text.lowercased().contains("cloudflare") }
    }

    /// Each source lives at `<repo base>/<id>/source.js`, next to `versioning.json`.
    private static func adapt(_ v: PaperbackVersioning, repoURL: URL) -> RepoIndex {
        let entries: [IndexEntry] = v.sources.map { m in
            let adult = (m.contentRating ?? "").uppercased() == "ADULT"
            let multi = (m.tags ?? []).contains { $0.text.lowercased().contains("multi") }
            return IndexEntry(id: "paperback.\(m.id.lowercased())", name: m.name, lang: multi ? "multi" : "en",
                              version: versionNumber(m.version), kind: .manga, types: nil, permissions: nil,
                              domains: nil, author: m.author, package: "\(m.id)/source.js", sha256: nil, signature: nil,
                              engine: .paperback, notes: adult ? "Adult content." : nil, homepage: m.websiteBaseURL,
                              sourceKey: m.id, adult: adult,
                              needsVerification: Self.needsVerification(m) ? true : nil)
        }
        let parts = repoURL.pathComponents.filter { $0 != "/" && $0 != "versioning.json" }
        let name = [repoURL.host, parts.first].compactMap { $0 }.joined(separator: "/")
        return RepoIndex(name: name.isEmpty ? "Paperback repository" : name, signingKey: nil, extensions: entries)
    }

    /// "1.2.3" becomes 1_002_003 so that newer versions compare higher.
    static func versionNumber(_ text: String?) -> Int {
        let parts = (text ?? "0").split(separator: ".").map { Int($0) ?? 0 }
        return (parts.count > 0 ? parts[0] : 0) * 1_000_000 + (parts.count > 1 ? parts[1] : 0) * 1_000 + (parts.count > 2 ? parts[2] : 0)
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
        if entry.engine == .paperback { return try await installPaperback(entry, from: repo) }
        guard let indexURL = URL(string: repo.url), indexURL.scheme == "https",
              let packageURL = URL(string: entry.package, relativeTo: indexURL)?.absoluteURL,
              packageURL.scheme == "https" else { throw RepoError.notHTTPS }

        let download = try await http.send(HTTPRequestSpec(url: packageURL), allowedHost: { _ in true }, maxBytes: 2_000_000)
        guard (200..<300).contains(download.status) else { throw RepoError.http(download.status) }
        let data = download.data

        let hash = Hashing.sha256Hex(data)
        guard let expected = entry.sha256?.lowercased(), hash == expected else { throw RepoError.hashMismatch }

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
        return try await finish(package: package, data: data, hash: hash, repo: repo, signed: signed)
    }

    /// Where a 0.8 bundle may live. Repositories publish `<id>/source.js` next to `versioning.json`; some use
    /// `index.js`; and a repository added without its version folder keeps its sources under `0.8/`.
    static func packageCandidates(_ entry: IndexEntry, indexURL: URL) -> [URL] {
        var relatives = [entry.package]
        if entry.package.hasSuffix("/source.js") {
            relatives.append(String(entry.package.dropLast("source.js".count)) + "index.js")
        }
        var out: [URL] = []
        func add(_ url: URL?) {
            guard let url = url?.absoluteURL, url.scheme == "https", !out.contains(url) else { return }
            out.append(url)
        }
        for relative in relatives { add(URL(string: relative, relativeTo: indexURL)) }
        if !indexURL.path.contains("/0.8/") {
            let folder = indexURL.deletingLastPathComponent().appendingPathComponent("0.8", isDirectory: true)
            for relative in relatives { add(URL(string: relative, relativeTo: folder)) }
        }
        return out
    }

    /// Paperback 0.9 bundles talk to a different host API (`Application.*`), which this app does not provide.
    static func looksLikeNineSource(_ script: String) -> Bool {
        // (`PaperbackExtensionBase` is not a marker: 0.8 bundles contain a class of that name too.)
        let nine = script.contains("Application.registerInterceptor") || script.contains("Application.scheduleRequest")
        return nine && !script.contains("App.createRequestManager")
    }

    /// Turns what the person pasted into the URL of a `versioning.json`: a folder is probed for its `0.8`
    /// sub-folder first, then for `versioning.json` directly. Links that already name a file are kept.
    public func resolveRepositoryURL(_ url: URL) async -> String {
        guard url.scheme == "https", url.pathExtension.lowercased() != "json" else { return url.absoluteString }
        let folder = url.absoluteString.hasSuffix("/") ? url.absoluteString : url.absoluteString + "/"
        var candidates: [String] = []
        if !folder.contains("/0.8/") { candidates.append(folder + "0.8/versioning.json") }
        candidates.append(folder + "versioning.json")
        for text in candidates {
            guard let candidate = URL(string: text),
                  let result = try? await http.send(HTTPRequestSpec(url: candidate), allowedHost: { _ in true }, maxBytes: 1_000_000),
                  (200..<300).contains(result.status) else { continue }
            return text
        }
        return folder + "versioning.json"
    }

    /// Paperback sources are a single JavaScript bundle with no published checksum. The app wraps the bundle in
    /// its own package, hashes THAT, and pins the hash: later tampering with the stored files is detected, but
    /// the download itself rests on HTTPS alone (the UI says so).
    private func installPaperback(_ entry: IndexEntry, from repo: RepoInfo) async throws -> InstallOutcome {
        guard let indexURL = URL(string: repo.url), indexURL.scheme == "https" else { throw RepoError.notHTTPS }
        let candidates = Self.packageCandidates(entry, indexURL: indexURL)
        guard !candidates.isEmpty else { throw RepoError.notHTTPS }

        var downloaded: String?
        var firstStatus: Int?
        var firstFailure: Error?
        for url in candidates {
            do {
                let download = try await http.send(HTTPRequestSpec(url: url), allowedHost: { _ in true }, maxBytes: 3_000_000)
                guard (200..<300).contains(download.status) else { firstStatus = firstStatus ?? download.status; continue }
                downloaded = String(decoding: download.data, as: UTF8.self)
                break
            } catch {
                firstFailure = firstFailure ?? error
            }
        }
        guard let script = downloaded else {
            if let firstFailure { throw firstFailure }
            if firstStatus == 404 || firstStatus == 403 { throw RepoError.packageNotFound(tried: candidates.count) }
            throw RepoError.http(firstStatus ?? 404)
        }
        if Self.looksLikeNineSource(script) { throw RepoError.unsupportedFormat("Paperback 0.9") }
        guard script.contains("Sources"), script.contains("getMangaDetails") else {
            throw RepoError.badPackage("This is not a Paperback source bundle.")
        }
        var capabilities = ["paperback-id:\(entry.sourceKey ?? entry.name)"]
        if entry.needsVerification == true { capabilities.append("challenge") }
        let manifest = SourceManifest(id: entry.id, name: entry.name, lang: entry.lang, version: entry.version,
                                      kind: entry.kind, domains: ["*"], capabilities: capabilities,
                                      types: [.sourceProvider], permissions: [.network],
                                      author: entry.author, homepage: entry.homepage, engine: .paperback)
        let package = ExtensionPackage(manifest: manifest, script: script)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(package)
        return try await finish(package: package, data: data, hash: Hashing.sha256Hex(data), repo: repo, signed: false)
    }

    private func finish(package: ExtensionPackage, data: Data, hash: String, repo: RepoInfo, signed: Bool) async throws -> InstallOutcome {
        let id = package.manifest.id
        let issues = package.manifest.validate()
        guard issues.isEmpty else { throw SourceStoreError.invalidManifest(issues) }

        if let installed = try await db.installedSources().first(where: { $0.id == id }),
           package.manifest.version < installed.manifest.version {
            throw RepoError.downgrade(installed: installed.manifest.version, offered: package.manifest.version)
        }

        try files.stage(data, id: id)
        do {
            try await db.installSource(package.manifest, packageSHA256: hash, repoURL: repo.url)
        } catch {
            files.discardStaged(id: id)
            throw error
        }
        try files.commit(id: id)
        return InstallOutcome(signed: signed)
    }

    /// Removes package folders that no installed source refers to.
    public func pruneOrphans() async {
        let ids = Set(((try? await db.installedSources()) ?? []).map(\.id))
        files.prune(keeping: ids)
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
