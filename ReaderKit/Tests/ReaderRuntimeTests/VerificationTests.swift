import XCTest
import ReaderCore
import ReaderPersistence
@testable import ReaderRuntime

final class ChallengeDetectionTests: XCTestCase {
    func testRecognisesCloudflareAndOtherBrowserChecks() {
        let page = "<html><head><title>Just a moment...</title></head><body>Checking your browser</body></html>"
        XCTAssertTrue(ChallengeDetector.isChallenge(status: 503, headers: [:], body: page))
        XCTAssertTrue(ChallengeDetector.isChallenge(status: 403, headers: ["server": "cloudflare"],
                                                    body: "<h1>Attention Required! | Cloudflare</h1>"))
        XCTAssertTrue(ChallengeDetector.isChallenge(status: 200, headers: ["cf-mitigated": "challenge"], body: ""))
        XCTAssertTrue(ChallengeDetector.isChallenge(status: 403, headers: [:], body: "DDoS-Guard checking"))
    }

    func testOrdinaryErrorsAreNotChallenges() {
        XCTAssertFalse(ChallengeDetector.isChallenge(status: 404, headers: [:], body: "Just a moment"))
        XCTAssertFalse(ChallengeDetector.isChallenge(status: 403, headers: [:], body: "Forbidden"))
        XCTAssertFalse(ChallengeDetector.isChallenge(status: 200, headers: [:], body: "<html>Just a moment</html>"))
        XCTAssertFalse(ChallengeDetector.isChallenge(status: 429, headers: ["server": "cloudflare"], body: "slow down"))
    }

    func testPaperbackSourcesOwnErrorTextCounts() {
        XCTAssertTrue(ChallengeDetector.looksLikeChallengeMessage(
            "CLOUDFLARE BYPASS ERROR:\nPlease go to the homepage of <X> and press the cloud icon."))
        XCTAssertFalse(ChallengeDetector.looksLikeChallengeMessage("The requested page was not found!"))
    }

    func testMarkerSurvivesBeingWrappedByAScript() {
        let url = URL(string: "https://site.test/manga/1?x=2")!
        let wrapped = "Failed to load: Error: \(JSChallenge.message(for: url)) (while fetching details)"
        XCTAssertEqual(JSChallenge.url(in: wrapped), url)
        XCTAssertNil(JSChallenge.url(in: "no marker here"))
        XCTAssertNil(JSChallenge.url(in: "reader.challenge:http://insecure.test/"), "only https pages are verified")
    }
}

final class VerificationStoreTests: XCTestCase {
    private func store() -> VerificationStore {
        VerificationStore(defaults: UserDefaults(suiteName: "verification-tests-\(UUID().uuidString)")!)
    }

    func testBaseDomainScopesSubdomains() {
        XCTAssertEqual(VerificationStore.baseDomain(of: "www.BatCave.biz"), "batcave.biz")
        XCTAssertEqual(VerificationStore.baseDomain(of: "a.b.example.co.uk"), "example.co.uk")
        XCTAssertEqual(VerificationStore.baseDomain(of: "example.com"), "example.com")
        XCTAssertTrue(VerificationStore.host("cdn.example.com", isCoveredBy: "example.com"))
        XCTAssertFalse(VerificationStore.host("notexample.com", isCoveredBy: "example.com"))
    }

    func testSessionCoversSubdomainsAndSuppliesItsUserAgent() {
        let store = store()
        XCTAssertNil(store.userAgent(forHost: "www.example.com"))
        store.record(VerifiedSession(domain: "example.com", userAgent: "UA-1", expiresAt: Date().addingTimeInterval(600)))
        XCTAssertEqual(store.userAgent(forHost: "www.example.com"), "UA-1")
        XCTAssertEqual(store.userAgent(forHost: "example.com"), "UA-1")
        XCTAssertNil(store.userAgent(forHost: "other.com"))
        if case .verified = store.status(forHost: "example.com") {} else { XCTFail("expected verified") }
    }

    func testExpiredSessionIsNotUsed() {
        let store = store()
        store.record(VerifiedSession(domain: "example.com", userAgent: "UA", expiresAt: Date().addingTimeInterval(-5)))
        XCTAssertNil(store.userAgent(forHost: "example.com"))
        XCTAssertEqual(store.status(forHost: "example.com"), .expired)
    }

    func testSessionsSurviveARelaunchAndCanBeForgotten() {
        let defaults = UserDefaults(suiteName: "verification-tests-\(UUID().uuidString)")!
        VerificationStore(defaults: defaults).record(VerifiedSession(domain: "example.com", userAgent: "UA"))
        let again = VerificationStore(defaults: defaults)
        XCTAssertEqual(again.userAgent(forHost: "example.com"), "UA")
        again.remove(domain: "example.com")
        XCTAssertNil(VerificationStore(defaults: defaults).userAgent(forHost: "example.com"))
    }

    func testVerifyingClearsThePendingChallengeForThatSite() {
        let store = store()
        store.noteChallenge(sourceId: "a", url: URL(string: "https://www.example.com/x")!)
        store.noteChallenge(sourceId: "b", url: URL(string: "https://other.com/")!)
        XCTAssertEqual(Set(store.pendingChallenges().keys), ["a", "b"])
        store.record(VerifiedSession(domain: "example.com", userAgent: "UA"))
        XCTAssertEqual(Set(store.pendingChallenges().keys), ["b"])
    }

    func testStoredCookiesAreAddedWhenAScriptSetsItsOwnCookieHeader() throws {
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "cookie-merge.test", .path: "/", .name: "cf_clearance",
                                                           .value: "token", .secure: "TRUE"]))
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }
        var request = URLRequest(url: URL(string: "https://cookie-merge.test/page")!)
        request.setValue("session=abc", forHTTPHeaderField: "Cookie")
        URLSessionHTTPClient.mergeStoredCookies(into: &request)
        let header = request.value(forHTTPHeaderField: "Cookie") ?? ""
        XCTAssertTrue(header.contains("session=abc") && header.contains("cf_clearance=token"), header)

        var own = URLRequest(url: URL(string: "https://cookie-merge.test/page")!)
        own.setValue("cf_clearance=mine", forHTTPHeaderField: "Cookie")
        URLSessionHTTPClient.mergeStoredCookies(into: &own)
        XCTAssertEqual(own.value(forHTTPHeaderField: "Cookie"), "cf_clearance=mine", "the script's own value wins")
    }
}

final class PaperbackCompatTests: XCTestCase {
    let indexURL = "https://repo.test/0.8/versioning.json"
    var repo: RepoInfo { RepoInfo(url: indexURL, name: "Repo") }

    private func publish(_ env: Env, intents: Int? = nil, bundle: String = paperbackDemo) {
        let intentsJSON = intents.map { ",\"intents\":\($0)" } ?? ""
        env.http.route(indexURL, text: """
            {"buildTime":"2026-01-01","sources":[{"id":"Demo","name":"Demo Source","version":"1.2.3","contentRating":"EVERYONE","websiteBaseURL":"https://demo.test"\(intentsJSON)}]}
            """)
        env.http.route("https://repo.test/0.8/Demo/source.js", text: bundle)
        env.http.route("https://demo.test/m/1", text: "<h1>Detail</h1>")
    }

    private func entry(_ env: Env) async throws -> IndexEntry {
        try await env.db.addRepo(url: indexURL, name: "Repo")
        let entries = await env.repos.listings().first?.index?.extensions ?? []
        return try XCTUnwrap(entries.first)
    }

    private func enable(_ env: Env) async throws {
        try await env.db.grantPermissions("paperback.demo", [.network])
        try await env.db.setSourceEnabled("paperback.demo", true)
    }

    func testIntentsBitMarksSourcesThatNeedVerification() async throws {
        let env = try Env()
        publish(env, intents: 21)                 // CLOUDFLARE_BYPASS_REQUIRED | HOMEPAGE_SECTIONS | MANGA_CHAPTERS
        let e = try await entry(env)
        XCTAssertEqual(e.needsVerification, true)
        try await env.repos.install(e, from: repo, signingKey: nil)
        let installed = try await env.db.installedSources()
        XCTAssertTrue(installed[0].manifest.capabilities.contains("challenge"))
        XCTAssertTrue(installed[0].manifest.capabilities.contains("paperback-id:Demo"))
    }

    func testSourcesWithoutTheBitAreNotFlagged() async throws {
        let env = try Env()
        publish(env, intents: 5)
        let e = try await entry(env)
        XCTAssertNil(e.needsVerification)
    }

    func testBundleNamedIndexJsIsFoundWhenSourceJsIsMissing() async throws {
        let env = try Env()
        publish(env)
        env.http.route("https://repo.test/0.8/Demo/source.js", status: 404, text: "")
        env.http.route("https://repo.test/0.8/Demo/index.js", text: paperbackDemo)
        try await env.repos.install(try await entry(env), from: repo, signingKey: nil)
        let installed = try await env.db.installedSources()
        XCTAssertEqual(installed.count, 1)
    }

    func testMissingBundleExplainsItself() async throws {
        let env = try Env()
        publish(env)
        env.http.route("https://repo.test/0.8/Demo/source.js", status: 404, text: "")
        do { try await env.repos.install(try await entry(env), from: repo, signingKey: nil); XCTFail() }
        catch { XCTAssertEqual(error as? RepoError, .packageNotFound(tried: 2)) }
    }

    func testPackageLocationsIncludeTheVersionFolderWhenTheRepositoryWasAddedWithoutIt() {
        let entry = IndexEntry(id: "paperback.demo", name: "Demo", lang: "en", version: 1, kind: .manga, types: nil,
                               permissions: nil, domains: nil, author: nil, package: "Demo/source.js", sha256: nil,
                               signature: nil, engine: .paperback, sourceKey: "Demo")
        let urls = RepoService.packageCandidates(entry, indexURL: URL(string: "https://repo.test/ext/versioning.json")!)
            .map(\.absoluteString)
        XCTAssertEqual(urls, ["https://repo.test/ext/Demo/source.js", "https://repo.test/ext/Demo/index.js",
                              "https://repo.test/ext/0.8/Demo/source.js", "https://repo.test/ext/0.8/Demo/index.js"])
    }

    func testParentFolderResolvesToItsZeroPointEightFolder() async throws {
        let env = try Env()
        env.http.route("https://repo.test/ext/0.8/versioning.json", text: "{}")
        let found = await env.repos.resolveRepositoryURL(URL(string: "https://repo.test/ext")!)
        XCTAssertEqual(found, "https://repo.test/ext/0.8/versioning.json")
        env.http.route("https://flat.test/versioning.json", text: "{}")
        let flat = await env.repos.resolveRepositoryURL(URL(string: "https://flat.test/")!)
        XCTAssertEqual(flat, "https://flat.test/versioning.json")
        let named = await env.repos.resolveRepositoryURL(URL(string: "https://repo.test/x/index.json")!)
        XCTAssertEqual(named, "https://repo.test/x/index.json", "a link to a file is kept as it is")
    }

    func testPaperbackNineRepositoryIsExplainedNotHalfInstalled() async throws {
        let env = try Env()
        let url = "https://repo.test/0.9/versioning.json"
        env.http.route(url, text: """
            {"buildTime":"x","builtWith":{"toolchain":"1.0.0"},"repository":{"name":"N"},
             "sources":[{"id":"AllManga","name":"AllManga","version":"1.0.0","capabilities":117,"language":"en"}]}
            """)
        try await env.db.addRepo(url: url, name: "Nine")
        let listings = await env.repos.listings()
        let listing = try XCTUnwrap(listings.first)
        XCTAssertNil(listing.index)
        XCTAssertTrue(listing.error?.contains("Paperback 0.9") ?? false, listing.error ?? "no error")
    }

    func testNineBundleIsRefusedAtInstall() {
        XCTAssertTrue(RepoService.looksLikeNineSource("Application.registerInterceptor('x'); class A {}"))
        XCTAssertFalse(RepoService.looksLikeNineSource(paperbackDemo))
        XCTAssertFalse(RepoService.looksLikeNineSource("class PaperbackExtensionBase {} App.createRequestManager({})"))
    }

    func testEightRepositoryThatNamesItsToolchainIsNotMistakenForNine() async throws {
        let env = try Env()
        env.http.route(indexURL, text: """
            {"buildTime":"x","sources":[{"id":"Demo","name":"Demo Source","version":"1.2.3","contentRating":"EVERYONE",
              "websiteBaseURL":"https://demo.test","intents":47}],
             "builtWith":{"toolchain":"0.8.0-alpha.47","types":"0.8.0-alpha.47"}}
            """)
        try await env.db.addRepo(url: indexURL, name: "Repo")
        let listings = await env.repos.listings()
        XCTAssertNil(listings.first?.error)
        XCTAssertEqual(listings.first?.index?.extensions.count, 1)
    }

    func testOlderRepositoryFlagsCloudflareFromItsTag() async throws {
        let env = try Env()
        env.http.route(indexURL, text: """
            {"buildTime":"x","sources":[
              {"id":"Demo","name":"Demo Source","version":"2.0.6","websiteBaseURL":"https://demo.test","tags":[{"text":"Cloudflare","type":"warning"}]},
              {"id":"Plain","name":"Plain","version":"1.0.0","websiteBaseURL":"https://plain.test","tags":[{"text":"Notifications","type":"success"}]}]}
            """)
        try await env.db.addRepo(url: indexURL, name: "Repo")
        let entries = await env.repos.listings().first?.index?.extensions ?? []
        XCTAssertEqual(entries.map { $0.needsVerification ?? false }, [true, false])
    }

    /// Paperback 0.5/0.6 bundles call `createRequestManager(...)`, `createManga(...)` etc. as plain globals and
    /// return `{ id, title: { text } }` tiles and a flat manga object.
    func testPaperbackSixSourcesRunThroughTheSameShim() async throws {
        let env = try Env()
        publish(env, bundle: paperbackOldDemo)
        try await env.repos.install(try await entry(env), from: repo, signingKey: nil)
        try await enable(env)

        let catalog = try await env.runtime.catalog(section: .manga)
        XCTAssertEqual(catalog.sections.first?.title, "Latest")
        XCTAssertEqual(catalog.sections.first?.items.map(\.title), ["Old One"])

        let found = try await env.runtime.search(section: .manga, query: "x")
        XCTAssertEqual(found.map(\.title), ["Old One"])

        let key = ItemKey(sourceId: "paperback.demo", url: "/m/1")
        try await env.db.upsertManga(Manga(key: key, title: "One"))
        let (manga, chapters) = try await env.runtime.details(of: key)
        XCTAssertEqual(manga.title, "Old One")
        XCTAssertEqual(manga.status, .ongoing, "0.6 reports status as a number")
        XCTAssertEqual(manga.genres, ["Action"])
        XCTAssertEqual(chapters.map(\.name), ["Ch 1"])
        let pages = try await env.runtime.pages(of: try XCTUnwrap(chapters.first).key)
        XCTAssertEqual(pages.map(\.imageURL.absoluteString), ["https://demo.test/p1.jpg"])
    }

    // MARK: Runtime behaviour

    func testBrowserCheckBecomesAVerificationRequest() async throws {
        let env = try Env()
        publish(env)
        env.http.route("https://demo.test/m/1", status: 503,
                       text: "<title>Just a moment...</title><div id=\"challenge-platform\"></div>")
        try await env.repos.install(try await entry(env), from: repo, signingKey: nil)
        try await enable(env)
        VerificationStore.shared.clearChallenge(sourceId: "paperback.demo")

        let key = ItemKey(sourceId: "paperback.demo", url: "/m/1")
        try await env.db.upsertManga(Manga(key: key, title: "One"))
        do { _ = try await env.runtime.details(of: key); XCTFail("expected a browser check") }
        catch { XCTAssertEqual(error as? SourceError, .challengeRequired(URL(string: "https://demo.test/m/1")!)) }
        XCTAssertNotNil(VerificationStore.shared.pendingChallenges()["paperback.demo"])

        let target = try await env.runtime.verificationTarget(for: "paperback.demo")
        XCTAssertEqual(target.url.absoluteString, "https://demo.test/m/1")
        XCTAssertEqual(target.domain, "demo.test")
        XCTAssertEqual(target.userAgent, URLSessionHTTPClient.userAgent)
        VerificationStore.shared.clearChallenge(sourceId: "paperback.demo")
    }

    func testSourcesOwnCloudflareErrorTextIsTreatedTheSameWay() async throws {
        let env = try Env()
        let throwing = paperbackDemo.replacingOccurrences(
            of: "async getMangaDetails(mangaId) {",
            with: "async getMangaDetails(mangaId) { throw new Error(\"CLOUDFLARE BYPASS ERROR:\\nPlease go to the homepage\");")
        publish(env, bundle: throwing)
        try await env.repos.install(try await entry(env), from: repo, signingKey: nil)
        try await enable(env)
        let key = ItemKey(sourceId: "paperback.demo", url: "/m/1")
        try await env.db.upsertManga(Manga(key: key, title: "One"))
        do { _ = try await env.runtime.details(of: key); XCTFail() }
        catch { XCTAssertEqual(error as? SourceError, .challengeRequired(URL(string: "https://demo.test")!)) }
        VerificationStore.shared.clearChallenge(sourceId: "paperback.demo")
    }

    func testRequestsPresentTheVerifiedUserAgent() {
        // The shared store is what image and script requests consult.
        VerificationStore.shared.record(VerifiedSession(domain: "agent.test", userAgent: "VerifiedUA"))
        defer { VerificationStore.shared.remove(domain: "agent.test") }
        XCTAssertEqual(VerificationStore.shared.userAgent(forHost: "cdn.agent.test"), "VerifiedUA")
    }
}

/// A Paperback 0.6-style source: global factories, flat manga object, `{ id, title: { text } }` tiles.
let paperbackOldDemo = #"""
var Sources = (function () {
  class Demo {
    constructor(cheerio) {
      this.cheerio = cheerio;
      this.requestManager = createRequestManager({ requestsPerSecond: 5, requestTimeout: 20000 });
    }
    async getMangaDetails(mangaId) {
      await this.requestManager.schedule(createRequestObject({ url: "https://demo.test" + mangaId, method: "GET" }), 1);
      return createManga({ id: mangaId, titles: ["Old One"], image: "https://demo.test/c.jpg", status: 1,
        author: "A", desc: "D",
        tags: [createTagSection({ id: "g", label: "genres", tags: [createTag({ id: "x", label: "Action" })] })] });
    }
    async getChapters(mangaId) {
      return [createChapter({ id: "c1", mangaId: mangaId, name: "Ch 1", langCode: "en", chapNum: 1, time: new Date(1700000000000) })];
    }
    async getChapterDetails(mangaId, chapterId) {
      return createChapterDetails({ id: chapterId, mangaId: mangaId, pages: ["https://demo.test/p1.jpg"], longStrip: false });
    }
    async getSearchResults(query) {
      return createPagedResults({ results: [createMangaTile({ id: "/m/1", image: "https://demo.test/c.jpg",
        title: createIconText({ text: "Old One" }) })] });
    }
    async getHomePageSections(callback) {
      const section = createHomeSection({ id: "latest", title: "Latest", view_more: true });
      section.items = [createMangaTile({ id: "/m/1", image: "https://demo.test/c.jpg", title: createIconText({ text: "Old One" }) })];
      callback(section);
    }
  }
  return { Demo };
})();
"""#
