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


let mangayomiDemo = #"""
const mangayomiSources = [{ "id": 123, "name": "Demo", "lang": "en", "baseUrl": "https://demo.test" }];
class DefaultExtension extends MProvider {
  constructor() { super(); this.client = new Client(); }
  getHeaders(url) { return { Referer: this.source.baseUrl + "/", "user-agent": this.getPreference("ua") }; }
  getPreference(key) { return new SharedPreferences().get(key); }
  async getPopular(page) {
    const res = await this.client.get(this.source.baseUrl + "/popular?p=" + page, this.getHeaders());
    const doc = new Document(res.body);
    const list = doc.select("div.item").map((e) => ({ name: e.selectFirst("h3").text, imageUrl: e.selectFirst("img").getSrc, link: e.selectFirst("a").getHref }));
    return { list, hasNextPage: doc.selectFirst("a.next") != null };
  }
  async getLatestUpdates(page) { return this.getPopular(page); }
  async search(query, page, filters) {
    const res = await this.client.get(this.source.baseUrl + "/s?q=" + encodeURIComponent(query));
    return { list: new Document(res.body).select("div.item").map((e) => ({ name: e.selectFirst("h3").text, imageUrl: "", link: e.selectFirst("a").getHref })), hasNextPage: false };
  }
  async getDetail(url) {
    const res = await this.client.get(this.source.baseUrl + url);
    const doc = new Document(res.body);
    const list = await this.client.get(this.source.baseUrl + url + "/chapters");
    const chapters = new Document(list.body).select("li a").map((a) => ({ name: a.text, url: a.getHref, dateUpload: "1700000000000" }));
    return { description: doc.selectFirst(".desc").text, imageUrl: doc.selectFirst("img").getSrc, author: "Au", genre: doc.select(".g").map((g) => g.text), status: 1, chapters };
  }
  async getPageList(url) {
    const res = await this.client.get(this.source.baseUrl + url);
    return new Document(res.body).select("img.p").map((i) => ({ url: i.attr("data-src") }));
  }
  getFilterList() { return []; }
  getSourcePreferences() { return [{ key: "ua", listPreference: { title: "UA", summary: "", valueIndex: 1, entries: ["x", "y"], entryValues: ["ua-x", "ua-y"] } }]; }
}
"""#

final class MangayomiTests: XCTestCase {
    private func setupRepo(_ env: Env, script: String = mangayomiDemo) {
        env.http.route("https://repo.test/index.json", text: #"""
            [{"name":"Demo","id":123,"baseUrl":"https://demo.test","lang":"en","version":"0.1.4","itemType":0,"sourceCodeUrl":"https://repo.test/demo.js","sourceCodeLanguage":1,"hasCloudflare":false},
             {"name":"Dart source","id":5,"baseUrl":"https://d.test","lang":"en","version":"0.0.1","itemType":0,"sourceCodeUrl":"https://repo.test/d.dart","sourceCodeLanguage":0},
             {"name":"Anime source","id":6,"baseUrl":"https://a.test","lang":"en","version":"0.0.1","itemType":1,"sourceCodeUrl":"https://repo.test/a.js","sourceCodeLanguage":1}]
            """#)
        env.http.route("https://repo.test/demo.js", text: script)
        env.http.route("https://demo.test/popular?p=1", text: """
            <div class="item"><a href="/m/1"><img src="/c/1.jpg"><h3> One </h3></a></div>
            <div class="item"><a href="/m/2"><img data-src="/c/2.jpg"><h3>Two</h3></a></div><a class="next">n</a>
            """)
        env.http.route("https://demo.test/s?q=x%20men", text: #"<div class="item"><a href="/m/9"><h3>Found</h3></a></div>"#)
        env.http.route("https://demo.test/m/1", text: #"<p class="desc">Desc here</p><img src="/big.jpg"><span class="g">Action</span>"#)
        env.http.route("https://demo.test/m/1/chapters", text: #"<ul><li><a href="/c/2">Ch 2</a></li><li><a href="/c/1">Ch 1</a></li></ul>"#)
        env.http.route("https://demo.test/c/1", text: #"<img class="p" data-src="/p/1.jpg"><img class="p" data-src="https://cdn.other.test/p/2.jpg">"#)
    }

    private func install(_ env: Env) async throws -> IndexEntry {
        try await env.addRepo()
        let listing = await env.repos.listings()
        let entries = listing.first?.index?.extensions ?? []
        XCTAssertEqual(entries.map(\.id), ["mangayomi.123"], "Dart and anime sources are not offered")
        XCTAssertEqual(entries.first?.version, 1004)
        XCTAssertNil(entries.first?.sha256)
        let entry = try XCTUnwrap(entries.first)
        try await env.repos.install(entry, from: env.repo, signingKey: nil)
        return entry
    }

    func testInstallsFromMangayomiIndexAndRunsEndToEnd() async throws {
        let env = try Env()
        setupRepo(env)
        _ = try await install(env)

        var s = try await env.db.installedSources()
        XCTAssertEqual(s[0].manifest.engine, .mangayomi)
        XCTAssertEqual(s[0].manifest.domains, ["*"])
        XCTAssertFalse(s[0].enabled, "installed disabled")
        do { _ = try await env.runtime.catalog(section: .manga); XCTFail() }
        catch { XCTAssertEqual(error as? SourceError, .notEnabled) }

        try await env.db.grantPermissions("mangayomi.123", [.network])
        try await env.db.setSourceEnabled("mangayomi.123", true)
        s = try await env.db.installedSources()
        XCTAssertTrue(s[0].enabled)

        let catalog = try await env.runtime.catalog(section: .manga)
        let first = try XCTUnwrap(catalog.sections.first)
        XCTAssertEqual(first.items.map(\.title), ["One", "Two"])
        XCTAssertEqual(first.items.map { $0.coverURL?.absoluteString }, ["https://demo.test/c/1.jpg", "https://demo.test/c/2.jpg"])

        let found = try await env.runtime.search(section: .manga, query: "x men")
        XCTAssertEqual(found.map(\.title), ["Found"])

        let key = ItemKey(sourceId: "mangayomi.123", url: "/m/1")
        try await env.db.upsertManga(Manga(key: key, title: "One"))
        let (manga, chapters) = try await env.runtime.details(of: key)
        XCTAssertEqual(manga.title, "One", "title is kept when the source's details have none")
        XCTAssertEqual(manga.summary, "Desc here")
        XCTAssertEqual(manga.status, .completed)
        XCTAssertEqual(chapters.map(\.name), ["Ch 2", "Ch 1"])
        XCTAssertEqual(chapters.first?.dateUpload, Date(timeIntervalSince1970: 1_700_000_000))

        let pages = try await env.runtime.pages(of: ItemKey(sourceId: "mangayomi.123", url: "/c/1"))
        XCTAssertEqual(pages.map(\.imageURL.absoluteString), ["https://demo.test/p/1.jpg", "https://cdn.other.test/p/2.jpg"])

        let guardOK = env.runtime.imageGuard.request(for: URL(string: "https://cdn.other.test/p/2.jpg")!, sourceId: "mangayomi.123")
        XCTAssertEqual(guardOK?.value(forHTTPHeaderField: "Referer"), "https://demo.test/")
        XCTAssertEqual(guardOK?.value(forHTTPHeaderField: "user-agent"), "ua-y", "preference default reaches the headers")
        XCTAssertNil(env.runtime.imageGuard.request(for: URL(string: "https://192.168.1.1/a.jpg")!, sourceId: "mangayomi.123"))
        XCTAssertNil(env.runtime.imageGuard.request(for: URL(string: "https://localhost/a.jpg")!, sourceId: "mangayomi.123"))
        XCTAssertNil(env.runtime.imageGuard.request(for: URL(string: "http://demo.test/a.jpg")!, sourceId: "mangayomi.123"))
    }

    func testAnySiteIsAllowedButLocalNetworksAreNot() async throws {
        let env = try Env()
        let evil = mangayomiDemo.replacingOccurrences(of: "this.source.baseUrl + \"/popular?p=\" + page",
                                                       with: "\"https://192.168.1.10/admin?p=\" + page")
        setupRepo(env, script: evil)
        _ = try await install(env)
        try await env.db.grantPermissions("mangayomi.123", [.network])
        try await env.db.setSourceEnabled("mangayomi.123", true)
        do { _ = try await env.runtime.catalog(section: .manga); XCTFail("LAN address must be blocked") }
        catch { XCTAssertTrue("\(error.localizedDescription)".contains("192.168.1.10"), "\(error)") }
        XCTAssertFalse(env.http.requested.contains { $0.host == "192.168.1.10" })
    }

    func testNonMangayomiScriptIsRejectedAtInstall() async throws {
        let env = try Env()
        setupRepo(env, script: "console.log('hello')")
        try await env.addRepo()
        let entries = await env.repos.listings().first?.index?.extensions ?? []
        do { try await env.repos.install(try XCTUnwrap(entries.first), from: env.repo, signingKey: nil); XCTFail() }
        catch { XCTAssertTrue("\(error.localizedDescription)".contains("not a Mangayomi")) }
        let none = try await env.db.installedSources()
        XCTAssertTrue(none.isEmpty)
    }
}

final class DownloadTests: XCTestCase {
    private func makeManager(_ env: Env) -> DownloadManager {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        let loader: DownloadManager.PageLoader = { request in
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data("IMAGE:\(request.url!.lastPathComponent)".utf8).write(to: tmp)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/jpeg"])!
            return (tmp, response)
        }
        return DownloadManager(db: env.db, runtime: env.runtime, root: root, loader: loader)
    }

    /// A source with one series and two chapters, set up through the real install path.
    private func setup() async throws -> (Env, DownloadManager, ItemKey, ItemKey, ItemKey) {
        let env = try Env()
        env.http.route("https://example.com/s/1", text: """
            <h1>First</h1><p class="summary">S</p><ul class="chapters"><li><a href="/ch/2">Chapter 2</a></li><li><a href="/ch/1">Chapter 1</a></li></ul>
            """)
        for n in ["1", "2"] {
            env.http.route("https://example.com/ch/\(n)", text: """
                <img class="page" data-src="/p/\(n)a.jpg"><img class="page" data-src="/p/\(n)b.jpg"><img class="page" data-src="/p/\(n)c.jpg">
                """)
        }
        let (entry, _) = try env.publish(script: scraperScript)
        try await env.installAndEnable(entry)
        await env.runtime.prepare()
        let series = ItemKey(sourceId: "test.source", url: "/s/1")
        let (manga, chapters) = try await env.runtime.details(of: series)
        try await env.db.upsertManga(manga)
        try await env.db.syncChapters(of: series, with: chapters)
        return (env, makeManager(env), series,
                ItemKey(sourceId: "test.source", url: "/ch/1"), ItemKey(sourceId: "test.source", url: "/ch/2"))
    }

    private func waitUntil(_ timeout: TimeInterval = 15, _ condition: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    func testDownloadsChapterAndServesItFromDisk() async throws {
        let (env, manager, _, ch1, _) = try await setup()
        await manager.enqueue([ch1])
        let done = await waitUntil { (try? await env.db.downloadInfo(ch1))?.state == .done }
        XCTAssertTrue(done, "chapter should finish downloading")

        let rows = try await env.db.downloadRows()
        XCTAssertEqual(rows.first?.pagesDone, 3)
        XCTAssertGreaterThan(rows.first?.bytes ?? 0, 0)
        let pages = await manager.localPages(for: ch1)
        XCTAssertEqual(pages?.count, 3)
        XCTAssertTrue(pages?.allSatisfy { $0.imageURL.isFileURL } ?? false)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(pages?.first?.imageURL)), "IMAGE:1a.jpg")
        let chapterRows = try await env.db.chapterRows(of: ItemKey(sourceId: "test.source", url: "/s/1"))
        XCTAssertEqual(chapterRows.first { $0.id == ch1 }?.downloadState, .done)

        await manager.delete([ch1])
        let gone = await manager.localPages(for: ch1)
        XCTAssertNil(gone)
    }

    func testPauseHoldsTheQueueUntilResumed() async throws {
        let (env, manager, _, ch1, _) = try await setup()
        await manager.setPaused(true)
        await manager.enqueue([ch1])
        try await Task.sleep(for: .milliseconds(700))
        let paused = try await env.db.downloadInfo(ch1)
        XCTAssertEqual(paused?.state, .queued, "nothing runs while paused")
        await manager.setPaused(false)
        let done = await waitUntil { (try? await env.db.downloadInfo(ch1))?.state == .done }
        XCTAssertTrue(done)
        UserDefaults.standard.removeObject(forKey: "downloads.paused")
    }

    func testStorageCleanupOnlyRemovesReadChapters() async throws {
        let (env, manager, _, ch1, ch2) = try await setup()
        await manager.enqueue([ch1, ch2])
        let both = await waitUntil {
            let a = (try? await env.db.downloadInfo(ch1))?.state, b = (try? await env.db.downloadInfo(ch2))?.state
            return a == .done && b == .done
        }
        XCTAssertTrue(both)

        let removedNothing = await manager.evictRead(toFit: 1)
        XCTAssertEqual(removedNothing, 0, "unread chapters are never evicted")

        try await env.db.markChapters([ch1], read: true)
        let removed = await manager.evictRead(toFit: 1)
        XCTAssertEqual(removed, 1)
        let first = await manager.localPages(for: ch1)
        let second = await manager.localPages(for: ch2)
        XCTAssertNil(first)
        XCTAssertNotNil(second)

        try await env.db.markChapters([ch2], read: true)
        let cleared = await manager.clearRead()
        XCTAssertEqual(cleared, 1)
    }

    func testDeleteAfterReadingAppliesOnlyWhenEnabledAndFinished() async throws {
        let (env, manager, _, ch1, _) = try await setup()
        await manager.enqueue([ch1])
        _ = await waitUntil { (try? await env.db.downloadInfo(ch1))?.state == .done }

        await manager.chapterClosed(ch1, finished: true)               // setting off
        let kept = await manager.localPages(for: ch1)
        XCTAssertNotNil(kept)

        var settings = DownloadSettings(); settings.deleteAfterReading = true
        await manager.apply(settings)
        await manager.chapterClosed(ch1, finished: false)              // not finished
        let stillThere = await manager.localPages(for: ch1)
        XCTAssertNotNil(stillThere)
        await manager.chapterClosed(ch1, finished: true)
        let removed = await manager.localPages(for: ch1)
        XCTAssertNil(removed)
    }
}
