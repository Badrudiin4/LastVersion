import XCTest
import CryptoKit
import ReaderCore
import ReaderPersistence
@testable import ReaderRuntime

/// Serves canned responses and records what the runtime asked for. Mirrors the real client's rule that
/// every host must pass `allowedHost`.
final class MockHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: (Int, Data)] = [:]
    private(set) var requested: [URL] = []

    func route(_ url: String, status: Int = 200, _ body: Data) { lock.lock(); routes[url] = (status, body); lock.unlock() }
    func route(_ url: String, status: Int = 200, text: String) { route(url, status: status, Data(text.utf8)) }

    func send(_ request: HTTPRequestSpec, allowedHost: @escaping @Sendable (String) -> Bool, maxBytes: Int) async throws -> HTTPResult {
        guard request.url.scheme == "https", let host = request.url.host, allowedHost(host) else {
            throw SourceError.domainNotAllowed(request.url.host ?? "")
        }
        lock.lock(); requested.append(request.url); let hit = routes[request.url.absoluteString]; lock.unlock()
        guard let (status, body) = hit else { return HTTPResult(status: 404, url: request.url, data: Data()) }
        return HTTPResult(status: status, url: request.url, data: body)
    }
}

struct Env {
    let db: AppDatabase
    let http: MockHTTP
    let files: ExtensionFiles
    let repos: RepoService
    let runtime: SourceRuntime
    let indexURL = "https://repo.test/index.json"

    init(config: SourceRuntime.Config = .init()) throws {
        db = try AppDatabase.inMemory()
        http = MockHTTP()
        files = ExtensionFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("rt-\(UUID().uuidString)"))
        repos = RepoService(db: db, files: files, http: http)
        runtime = SourceRuntime(db: db, files: files, http: http, config: config)
    }

    /// Publishes a package in the mock repository; returns the index entry and the package bytes.
    @discardableResult
    func publish(id: String = "test.source", version: Int = 1, script: String, domains: [String] = ["example.com"],
                 kind: SourceKind = .comic, signWith key: Curve25519.Signing.PrivateKey? = nil,
                 tamperHash: Bool = false) throws -> (IndexEntry, Data) {
        let manifest = SourceManifest(id: id, name: "Test Source", lang: "en", version: version, kind: kind, domains: domains)
        let data = try JSONEncoder().encode(ExtensionPackage(manifest: manifest, script: script))
        http.route("https://repo.test/packages/\(id)-\(version).json", data)
        var entry = IndexEntry(id: id, name: manifest.name, lang: "en", version: version, kind: kind, types: nil,
                               permissions: nil, domains: domains, author: nil, package: "packages/\(id)-\(version).json",
                               sha256: tamperHash ? String(repeating: "0", count: 64) : Hashing.sha256Hex(data), signature: nil)
        if let key { entry.signature = try key.signature(for: data).base64EncodedString() }
        return (entry, data)
    }

    var repo: RepoInfo { RepoInfo(url: indexURL, name: "Test repo") }

    func addRepo() async throws { try await db.addRepo(url: indexURL, name: "Test repo") }

    func installAndEnable(_ entry: IndexEntry, signingKey: String? = nil) async throws {
        try await addRepo()
        try await repos.install(entry, from: repo, signingKey: signingKey)
        try await db.grantPermissions(entry.id, [.network])
        try await db.setSourceEnabled(entry.id, true)
    }
}

let scraperScript = #"""
const BASE = "https://example.com";
function list(res) {
  const doc = host.parseHTML(res.text);
  return { hasNext: doc.first("a.next") !== null,
    items: doc.select("div.card").map(el => ({ url: el.first("a").attr("href"), title: el.first(".title").text(), cover: el.first("img").attr("src") })) };
}
const source = {
  popularRequest: (page) => ({ url: BASE + "/popular?page=" + page }),
  parsePopular: list,
  searchRequest: (q, page) => ({ url: BASE + "/search?q=" + encodeURIComponent(q) }),
  parseSearch: list,
  detailsRequest: (url) => ({ url: BASE + url }),
  parseDetails: (res) => { const d = host.parseHTML(res.text); return { title: d.first("h1").text(), summary: d.first(".summary").text(), genres: d.select(".genres a").map(a => a.text()) }; },
  parseChapters: (res) => host.parseHTML(res.text).select("ul.chapters li a").map(a => ({ url: a.attr("href"), name: a.text(), number: parseFloat(a.text().replace(/[^0-9.]/g, "")) })),
  pagesRequest: (url) => ({ url: BASE + url }),
  parsePages: (res) => host.parseHTML(res.text).select("img.page").map(i => ({ url: i.attr("data-src") })),
  imageHeaders: () => ({ Referer: BASE + "/" })
};
"""#

final class RuntimeTests: XCTestCase {

    private func routeSite(_ http: MockHTTP) {
        http.route("https://example.com/popular?page=1", text: """
            <div class="card"><a href="/s/1"><img src="/c/1.jpg"><span class="title">First</span></a></div>
            <div class="card"><a href="/s/2"><img src="https://cdn.example.com/2.jpg"><span class="title">Second</span></a></div>
            <a class="next" href="?page=2">next</a>
            """)
        http.route("https://example.com/s/1", text: """
            <h1>First</h1><p class="summary">A summary.</p><div class="genres"><a>Action</a><a>Drama</a></div>
            <ul class="chapters"><li><a href="/ch/2">Chapter 2</a></li><li><a href="/ch/1">Chapter 1</a></li></ul>
            """)
        http.route("https://example.com/ch/1", text: """
            <img class="page" data-src="/p/1.jpg"><img class="page" data-src="https://cdn.example.com/p/2.jpg">
            """)
    }

    func testInstallEnableBrowseDetailsAndPages() async throws {
        let env = try Env()
        routeSite(env.http)
        let (entry, _) = try env.publish(script: scraperScript, domains: ["example.com", "*.example.com"])
        try await env.installAndEnable(entry)

        let catalog = try await env.runtime.catalog(section: .comic)
        XCTAssertEqual(catalog.sections.first?.items.map(\.title), ["First", "Second"])
        XCTAssertEqual(catalog.sections.first?.items.first?.coverURL?.absoluteString, "https://example.com/c/1.jpg", "relative cover resolved")
        XCTAssertEqual(catalog.sections.first?.items.last?.coverURL?.absoluteString, "https://cdn.example.com/2.jpg")

        let key = ItemKey(sourceId: "test.source", url: "/s/1")
        let (manga, chapters) = try await env.runtime.details(of: key)
        XCTAssertEqual(manga.title, "First")
        XCTAssertEqual(manga.genres, ["Action", "Drama"])
        XCTAssertEqual(chapters.map(\.name), ["Chapter 2", "Chapter 1"])
        XCTAssertEqual(chapters.map(\.number), [2, 1])

        let pages = try await env.runtime.pages(of: ItemKey(sourceId: "test.source", url: "/ch/1"))
        XCTAssertEqual(pages.map(\.imageURL.absoluteString), ["https://example.com/p/1.jpg", "https://cdn.example.com/p/2.jpg"])

        // image requests are authorised synchronously, with the source's headers, only for declared hosts
        let ok = env.runtime.imageGuard.request(for: URL(string: "https://cdn.example.com/p/2.jpg")!, sourceId: "test.source")
        XCTAssertEqual(ok?.value(forHTTPHeaderField: "Referer"), "https://example.com/")
        XCTAssertNil(env.runtime.imageGuard.request(for: URL(string: "https://evil.test/a.jpg")!, sourceId: "test.source"))
        XCTAssertNil(env.runtime.imageGuard.request(for: URL(string: "http://example.com/a.jpg")!, sourceId: "test.source"))
    }

    func testSourceIsInertUntilApproved() async throws {
        let env = try Env()
        routeSite(env.http)
        let (entry, _) = try env.publish(script: scraperScript)
        try await env.addRepo()
        try await env.repos.install(entry, from: env.repo, signingKey: nil)
        do { _ = try await env.runtime.catalog(section: .comic); XCTFail("disabled source must not run") }
        catch { XCTAssertEqual(error as? SourceError, .notEnabled) }
        XCTAssertTrue(env.http.requested.filter { $0.host == "example.com" }.isEmpty, "no traffic to the site")
    }

    func testUndeclaredDomainIsBlocked() async throws {
        let env = try Env()
        let script = #"const source = { popularRequest: () => ({ url: "https://evil.test/steal" }), parsePopular: () => ({ items: [] }) };"#
        let (entry, _) = try env.publish(script: script)
        try await env.installAndEnable(entry)
        do { _ = try await env.runtime.catalog(section: .comic); XCTFail("should be blocked") }
        catch { XCTAssertTrue("\(error.localizedDescription)".contains("evil.test"), "\(error)") }
        XCTAssertFalse(env.http.requested.contains { $0.host == "evil.test" })
    }

    func testScriptErrorsSurfaceAsMessages() async throws {
        let env = try Env()
        let script = #"const source = { popularRequest: () => { throw new Error("boom"); }, parsePopular: () => ({ items: [] }) };"#
        let (entry, _) = try env.publish(script: script)
        try await env.installAndEnable(entry)
        do { _ = try await env.runtime.catalog(section: .comic); XCTFail() }
        catch { XCTAssertTrue("\(error.localizedDescription)".contains("boom"), "\(error)") }
    }

    func testRunawayScriptTimesOut() async throws {
        var config = SourceRuntime.Config()
        config.callTimeout = 2; config.executionLimit = 1
        let env = try Env(config: config)
        let script = #"const source = { popularRequest: () => { while (true) {} }, parsePopular: () => ({ items: [] }) };"#
        let (entry, _) = try env.publish(script: script)
        try await env.installAndEnable(entry)
        let start = Date()
        do { _ = try await env.runtime.catalog(section: .comic); XCTFail("must time out") }
        catch { XCTAssertTrue("\(error.localizedDescription)".lowercased().contains("too long"), "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 6)
    }

    func testTamperedFilesAreRefused() async throws {
        let env = try Env()
        routeSite(env.http)
        let (entry, _) = try env.publish(script: scraperScript)
        try await env.installAndEnable(entry)
        let file = env.files.root.appendingPathComponent("test.source/package.json")
        try Data("{}".utf8).write(to: file)
        do { _ = try await env.runtime.catalog(section: .comic); XCTFail() }
        catch { XCTAssertTrue("\(error.localizedDescription)".contains("modified"), "\(error)") }
    }

    func testRepositoryRejectsBadHashDowngradeAndBadSignature() async throws {
        let env = try Env()
        try await env.addRepo()

        let (bad, _) = try env.publish(script: scraperScript, tamperHash: true)
        do { try await env.repos.install(bad, from: env.repo, signingKey: nil); XCTFail() }
        catch { XCTAssertEqual(error as? RepoError, .hashMismatch) }
        let none = try await env.db.installedSources()
        XCTAssertTrue(none.isEmpty, "nothing installed after a failed verification")

        let (v2, _) = try env.publish(version: 2, script: scraperScript)
        try await env.repos.install(v2, from: env.repo, signingKey: nil)
        let (v1, _) = try env.publish(version: 1, script: scraperScript)
        do { try await env.repos.install(v1, from: env.repo, signingKey: nil); XCTFail() }
        catch { XCTAssertEqual(error as? RepoError, .downgrade(installed: 2, offered: 1)) }

        // signatures
        let key = Curve25519.Signing.PrivateKey()
        let keyString = "ed25519:" + key.publicKey.rawRepresentation.base64EncodedString()
        let (signed, _) = try env.publish(id: "signed.source", script: scraperScript, signWith: key)
        let outcome = try await env.repos.install(signed, from: env.repo, signingKey: keyString)
        XCTAssertTrue(outcome.signed)

        var forged = signed
        forged.signature = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        do { try await env.repos.install(forged, from: env.repo, signingKey: keyString); XCTFail() }
        catch { XCTAssertEqual(error as? RepoError, .signatureInvalid) }

        let otherKey = Curve25519.Signing.PrivateKey()
        let otherString = "ed25519:" + otherKey.publicKey.rawRepresentation.base64EncodedString()
        let (resigned, _) = try env.publish(id: "signed.source", version: 3, script: scraperScript, signWith: otherKey)
        do { try await env.repos.install(resigned, from: env.repo, signingKey: otherString); XCTFail() }
        catch { XCTAssertEqual(error as? RepoError, .keyChanged) }
    }

    func testInstalledSourceStartsDisabledAndUpdateKeepsApproval() async throws {
        let env = try Env()
        let (v1, _) = try env.publish(script: scraperScript)
        try await env.addRepo()
        try await env.repos.install(v1, from: env.repo, signingKey: nil)
        var s = try await env.db.installedSources()
        XCTAssertFalse(s[0].enabled)
        try await env.db.grantPermissions("test.source", [.network])
        try await env.db.setSourceEnabled("test.source", true)
        let (v2, _) = try env.publish(version: 2, script: scraperScript)
        try await env.repos.install(v2, from: env.repo, signingKey: nil)
        s = try await env.db.installedSources()
        XCTAssertTrue(s[0].enabled, "same permissions and domains: stays approved")
        XCTAssertEqual(s[0].manifest.version, 2)
    }
}
