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


let paperbackDemo = #"""
"use strict";
var Sources = (() => {
  class Demo {
    constructor(cheerio) {
      this.cheerio = cheerio;
      this.baseUrl = "https://demo.test";
      this.requestManager = App.createRequestManager({
        requestsPerSecond: 5, requestTimeout: 20000,
        interceptor: {
          interceptRequest: async (request) => { request.headers = Object.assign({}, request.headers, { Referer: "https://demo.test/", "user-agent": "DemoUA" }); return request; },
          interceptResponse: async (response) => response
        }
      });
    }
    async load(path) {
      const res = await this.requestManager.schedule(App.createRequest({ url: this.baseUrl + path, method: "GET" }), 1);
      return this.cheerio.load(res.data);
    }
    tiles($) {
      return $("div.item").toArray().map((el) => App.createPartialSourceManga({
        mangaId: $(el).find("a").attr("href"), image: $(el).find("img").attr("src"), title: $(el).find("h3").text().trim() }));
    }
    async getHomePageSections(callback) {
      callback(App.createHomeSection({ id: "popular", title: "Popular", items: [], containsMoreItems: true }));
      const $ = await this.load("/popular");
      callback(App.createHomeSection({ id: "popular", title: "Popular", items: this.tiles($), containsMoreItems: true }));
    }
    async getSearchResults(query) {
      const $ = await this.load("/s?q=" + encodeURIComponent(query.title));
      return App.createPagedResults({ results: this.tiles($) });
    }
    async getMangaDetails(mangaId) {
      const $ = await this.load(mangaId);
      return App.createSourceManga({ id: mangaId, mangaInfo: App.createMangaInfo({
        titles: [$("h1").text()], image: $("img").attr("src"), status: "Completed", author: "Au", artist: "Ar", desc: $(".desc").text(),
        tags: [App.createTagSection({ id: "genres", label: "genres", tags: [App.createTag({ id: "a", label: "Action" })] })] }) });
    }
    async getChapters(mangaId) {
      return [App.createChapter({ id: "c2", name: "Ch 2", chapNum: 2, langCode: "en", time: new Date(1700000000000), group: "G" }),
              App.createChapter({ id: "c1", name: "Ch 1", chapNum: 1, langCode: "en", time: new Date(1600000000000) })];
    }
    async getChapterDetails(mangaId, chapterId) {
      const $ = await this.load("/read/" + chapterId);
      return App.createChapterDetails({ id: chapterId, mangaId, pages: $("img.p").toArray().map((el) => $(el).attr("data-src")) });
    }
  }
  return { Demo };
})();
"""#

final class PaperbackTests: XCTestCase {
    let indexURL = "https://repo.test/0.8/versioning.json"
    var repo: RepoInfo { RepoInfo(url: indexURL, name: "Repo") }

    private func setup(_ env: Env, bundle: String = paperbackDemo) {
        env.http.route(indexURL, text: #"""
            {"buildTime":"2026-01-01","sources":[
              {"id":"Demo","name":"Demo Source","version":"1.2.3","contentRating":"EVERYONE","websiteBaseURL":"https://demo.test","tags":[{"text":"English","type":"default"}]},
              {"id":"Spicy","name":"Spicy","version":"0.1.0","contentRating":"ADULT","websiteBaseURL":"https://spicy.test","tags":[{"text":"Multi Language","type":"default"}]}]}
            """#)
        env.http.route("https://repo.test/0.8/Demo/source.js", text: bundle)
        env.http.route("https://demo.test/popular", text: """
            <div class="item"><a href="/m/1"><img src="/c/1.jpg"><h3> One </h3></a></div>
            <div class="item"><a href="/m/2"><img src="https://cdn.other.test/2.jpg"><h3>Two</h3></a></div>
            """)
        env.http.route("https://demo.test/s?q=x%20men", text: #"<div class="item"><a href="/m/9"><h3>Found</h3></a></div>"#)
        env.http.route("https://demo.test/m/1", text: #"<h1>Detail One</h1><img src="/big.jpg"><p class="desc">Desc here</p>"#)
        env.http.route("https://demo.test/read/c1", text: #"<img class="p" data-src="/p/1.jpg"><img class="p" data-src="https://cdn.other.test/p/2.jpg">"#)
    }

    @discardableResult
    private func install(_ env: Env) async throws -> [IndexEntry] {
        try await env.db.addRepo(url: indexURL, name: "Repo")
        let entries = await env.repos.listings().first?.index?.extensions ?? []
        XCTAssertEqual(entries.map(\.id), ["paperback.demo", "paperback.spicy"])
        XCTAssertEqual(entries.map { $0.adult ?? false }, [false, true])
        XCTAssertEqual(entries.map(\.lang), ["en", "multi"])
        XCTAssertEqual(entries.first?.version, 1_002_003)
        XCTAssertNil(entries.first?.sha256)
        try await env.repos.install(try XCTUnwrap(entries.first), from: repo, signingKey: nil)
        return entries
    }

    private func enable(_ env: Env) async throws {
        try await env.db.grantPermissions("paperback.demo", [.network])
        try await env.db.setSourceEnabled("paperback.demo", true)
    }

    func testInstallsFromVersioningJsonAndRunsEndToEnd() async throws {
        let env = try Env()
        setup(env)
        try await install(env)

        var s = try await env.db.installedSources()
        XCTAssertEqual(s[0].manifest.engine, .paperback)
        XCTAssertEqual(s[0].manifest.domains, ["*"])
        XCTAssertFalse(s[0].enabled, "installed disabled")
        do { _ = try await env.runtime.catalog(section: .manga); XCTFail() }
        catch { XCTAssertEqual(error as? SourceError, .notEnabled) }

        try await enable(env)
        s = try await env.db.installedSources()
        XCTAssertTrue(s[0].enabled)

        let catalog = try await env.runtime.catalog(section: .manga)
        let first = try XCTUnwrap(catalog.sections.first)
        XCTAssertEqual(first.title, "Popular")
        XCTAssertEqual(first.items.map(\.title), ["One", "Two"])
        XCTAssertEqual(first.items.map { $0.coverURL?.absoluteString }, ["https://demo.test/c/1.jpg", "https://cdn.other.test/2.jpg"])

        do { _ = try await env.runtime.catalog(section: .manga, sources: ["nothing.here"]); XCTFail("an unknown source matches nothing") }
        catch { XCTAssertEqual(error as? SourceError, .notEnabled) }
    }

    func testSearchDetailsPagesAndImageHeaders() async throws {
        let env = try Env()
        setup(env)
        try await install(env)
        try await enable(env)

        let found = try await env.runtime.search(section: .manga, query: "x men")
        XCTAssertEqual(found.map(\.title), ["Found"])
        do { _ = try await env.runtime.search(section: .manga, query: "x men", sources: ["other.source"]); XCTFail("scoped away from this source") }
        catch { XCTAssertEqual(error as? SourceError, .notEnabled, "scoping to another source skips this one") }

        let key = ItemKey(sourceId: "paperback.demo", url: "/m/1")
        try await env.db.upsertManga(Manga(key: key, title: "One"))
        let (manga, chapters) = try await env.runtime.details(of: key)
        XCTAssertEqual(manga.title, "Detail One")
        XCTAssertEqual(manga.summary, "Desc here")
        XCTAssertEqual(manga.status, .completed)
        XCTAssertEqual(manga.genres, ["Action"])
        XCTAssertEqual(chapters.map(\.name), ["Ch 2", "Ch 1"])
        XCTAssertEqual(chapters.map(\.number), [2, 1])
        XCTAssertEqual(chapters.first?.dateUpload, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(chapters.first?.scanlator, "G")

        // chapter ids carry the series id, as Paperback's API needs both to load pages
        let c1 = try XCTUnwrap(chapters.last)
        let pages = try await env.runtime.pages(of: c1.key)
        XCTAssertEqual(pages.map(\.imageURL.absoluteString), ["https://demo.test/p/1.jpg", "https://cdn.other.test/p/2.jpg"])

        let ok = env.runtime.imageGuard.request(for: URL(string: "https://cdn.other.test/p/2.jpg")!, sourceId: "paperback.demo")
        XCTAssertEqual(ok?.value(forHTTPHeaderField: "Referer"), "https://demo.test/", "interceptor headers reach image requests")
        XCTAssertEqual(ok?.value(forHTTPHeaderField: "user-agent"), "DemoUA")
        XCTAssertNil(env.runtime.imageGuard.request(for: URL(string: "https://192.168.1.1/a.jpg")!, sourceId: "paperback.demo"))
        XCTAssertNil(env.runtime.imageGuard.request(for: URL(string: "http://demo.test/a.jpg")!, sourceId: "paperback.demo"))
    }

    func testLocalNetworkAddressesAreBlocked() async throws {
        let env = try Env()
        setup(env, bundle: paperbackDemo.replacingOccurrences(of: "this.baseUrl + path", with: "\"https://192.168.1.10\" + path"))
        try await install(env)
        try await enable(env)
        do { _ = try await env.runtime.catalog(section: .manga); XCTFail("LAN address must be blocked") }
        catch { XCTAssertTrue("\(error.localizedDescription)".contains("192.168.1.10"), "\(error)") }
        XCTAssertFalse(env.http.requested.contains { $0.host == "192.168.1.10" })
    }

    func testNonPaperbackScriptIsRejectedAtInstall() async throws {
        let env = try Env()
        setup(env, bundle: "console.log('hello')")
        try await env.db.addRepo(url: indexURL, name: "Repo")
        let entries = await env.repos.listings().first?.index?.extensions ?? []
        do { try await env.repos.install(try XCTUnwrap(entries.first), from: repo, signingKey: nil); XCTFail() }
        catch { XCTAssertTrue("\(error.localizedDescription)".contains("not a Paperback")) }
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
