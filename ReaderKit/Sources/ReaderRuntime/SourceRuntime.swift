import Foundation
import ReaderCore
import ReaderPersistence

public struct SeriesListing: Sendable {
    public var items: [Manga]
    public var hasNext: Bool
}

public struct CatalogSectionData: Sendable {
    public var title: String
    public var items: [Manga]
}

public struct CatalogData: Sendable {
    public var featured: [Manga]
    public var sections: [CatalogSectionData]
    /// Per-source failures when other sources still worked.
    public var warnings: [String]
}

// Shapes an extension script returns (decoded from its JSON).
private struct JSRequest: Decodable { var url: String; var method: String?; var headers: [String: String]?; var body: String? }
private struct JSSeries: Decodable { var url: String; var title: String; var cover: String?; var rating: Double? }
private struct JSSeriesPage: Decodable { var items: [JSSeries]; var hasNext: Bool? }
private struct JSDetails: Decodable {
    var title: String?; var cover: String?; var author: String?; var artist: String?
    var summary: String?; var genres: [String]?; var status: String?; var rating: Double?
    /// Script-driven (Mangayomi) sources return their chapters together with the details.
    var chapters: [JSChapter]?
}
private struct JSHomeSection: Decodable { var title: String; var items: [JSSeries]; var hasNext: Bool? }
private struct JSChapter: Decodable { var url: String; var name: String; var number: Double?; var scanlator: String?; var dateUpload: Double? }
private struct JSPageEntry: Decodable { var url: String; var headers: [String: String]? }

private struct Fetched { let object: [String: Any]; let url: URL }

public actor SourceRuntime {
    public struct Config: Sendable {
        public var callTimeout: TimeInterval = 20          // watchdog around every script call
        public var asyncTimeout: TimeInterval = 90         // whole script-driven operation (several requests)
        public var executionLimit: TimeInterval = 15       // hard stop inside JavaScriptCore, when available
        public var minRequestInterval: TimeInterval = 0.35 // per source
        public var maxResponseBytes = 8_000_000
        public var timeoutsBeforeDisable = 3
        public init() {}
    }

    private struct Cached { let source: JSSource; let sha: String }

    private let db: AppDatabase
    private let files: ExtensionFiles
    private let http: HTTPClient
    private let config: Config
    private let limiter: RateLimiter
    private var cache: [SourceID: Cached] = [:]
    private var timeouts: [SourceID: Int] = [:]
    public nonisolated let imageGuard = ImageGuard()

    public init(db: AppDatabase, files: ExtensionFiles, http: HTTPClient, config: Config = Config()) {
        self.db = db; self.files = files; self.http = http; self.config = config
        self.limiter = RateLimiter(minInterval: config.minRequestInterval)
    }

    // MARK: Lifecycle

    /// Loads every enabled source so image requests can be authorised synchronously. Failures are ignored here
    /// and show up when the source is actually used.
    public func prepare() async {
        guard let sources = try? await db.installedSources() else { return }
        for installed in sources {
            if installed.enabled { _ = try? await load(installed) } else { evict(installed.id) }
        }
    }

    public func evict(_ id: SourceID) {
        cache[id] = nil
        imageGuard.remove(id)
    }

    // MARK: Public operations

    public func catalog(section: SourceKind, sources only: Set<SourceID>? = nil) async throws -> CatalogData {
        var sources = try await usableSources(in: section)
        if let only { sources = sources.filter { only.contains($0.id) } }
        guard !sources.isEmpty else { throw SourceError.notEnabled }

        struct Part { var name: String; var popular: SeriesListing?; var latest: SeriesListing?; var error: String?; var home: [CatalogSectionData] = [] }
        var parts: [Part] = []
        await withTaskGroup(of: Part.self) { group in
            for installed in sources {
                group.addTask {
                    do {
                        if installed.manifest.engine == .paperback {
                            let home = try await self.homeSections(installed.id)
                            return Part(name: installed.manifest.name, popular: nil, latest: nil, error: nil, home: home)
                        }
                        let popular = try await self.listing(installed.id, page: 1, latest: false)
                        let latest = try? await self.listing(installed.id, page: 1, latest: true)
                        return Part(name: installed.manifest.name, popular: popular, latest: latest, error: nil)
                    } catch {
                        return Part(name: installed.manifest.name, popular: nil, latest: nil,
                                    error: "\(installed.manifest.name): \(error.localizedDescription)")
                    }
                }
            }
            for await part in group { parts.append(part) }
        }
        parts.sort { $0.name < $1.name }

        let multiple = sources.count > 1
        var sections: [CatalogSectionData] = []
        for part in parts {
            if let p = part.popular, !p.items.isEmpty {
                sections.append(CatalogSectionData(title: multiple ? "Popular · \(part.name)" : "Popular", items: Array(p.items.prefix(20))))
            }
            if let l = part.latest, !l.items.isEmpty {
                sections.append(CatalogSectionData(title: multiple ? "Latest · \(part.name)" : "Latest", items: Array(l.items.prefix(20))))
            }
        }
        for part in parts {
            for sec in part.home where !sec.items.isEmpty {
                sections.append(CatalogSectionData(title: multiple ? "\(sec.title) · \(part.name)" : sec.title,
                                                   items: Array(sec.items.prefix(20))))
            }
        }
        let warnings = parts.compactMap(\.error)
        if sections.isEmpty, let first = warnings.first { throw SourceError.runtime(first) }
        let featured = parts.compactMap { $0.popular?.items }.first.map { Array($0.prefix(6)) }
            ?? parts.compactMap { $0.home.first?.items }.first.map { Array($0.prefix(6)) } ?? []
        return CatalogData(featured: featured, sections: sections, warnings: warnings)
    }

    public func search(section: SourceKind, query: String, sources only: Set<SourceID>? = nil) async throws -> [Manga] {
        var sources = try await usableSources(in: section)
        if let only { sources = sources.filter { only.contains($0.id) } }
        guard !sources.isEmpty else { throw SourceError.notEnabled }
        var results: [(String, [Manga])] = []
        var firstError: Error?
        await withTaskGroup(of: (String, Result<[Manga], Error>).self) { group in
            for installed in sources {
                group.addTask {
                    do {
                        let listing = try await self.searchListing(installed.id, query: query)
                        return (installed.manifest.name, .success(listing.items))
                    } catch { return (installed.manifest.name, .failure(error)) }
                }
            }
            for await (name, result) in group {
                switch result {
                case .success(let items): results.append((name, items))
                case .failure(let error): firstError = firstError ?? error
                }
            }
        }
        if results.isEmpty, let firstError { throw firstError }
        return results.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
    }

    public func details(of key: ItemKey) async throws -> (manga: Manga, chapters: [Chapter]) {
        let knownTitle = (try? await db.manga(key))?.title
        return try await perform(key.sourceId) { installed, source in
            let d: JSDetails
            let rawChapters: [JSChapter]
            let base: URL
            if installed.manifest.engine == .paperback {
                d = try await self.asyncCall(source, "details", [key.url], as: JSDetails.self)
                rawChapters = d.chapters ?? []
                base = Self.baseURL(installed)
            } else {
                let detailsResponse = try await self.fetch(installed, source, request: "detailsRequest", args: [key.url])
                d = try await self.parse(source, "parseDetails", detailsResponse, as: JSDetails.self)
                let chaptersResponse: Fetched
                if try await source.has("chaptersRequest", timeout: self.config.callTimeout) {
                    chaptersResponse = try await self.fetch(installed, source, request: "chaptersRequest", args: [key.url])
                } else {
                    chaptersResponse = detailsResponse
                }
                rawChapters = try await self.parse(source, "parseChapters", chaptersResponse, as: [JSChapter].self)
                base = detailsResponse.url
            }
            let title = (d.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let manga = Manga(
                key: key, title: title.nonEmpty ?? knownTitle ?? "Untitled",
                coverURL: Self.resolve(d.cover, base: base), author: d.author, artist: d.artist,
                summary: d.summary, genres: d.genres ?? [],
                status: PublicationStatus(rawValue: d.status ?? "") ?? .unknown, rating: d.rating)
            let chapters: [Chapter] = rawChapters.compactMap { c in
                guard !c.url.isEmpty else { return nil }
                return Chapter(key: ItemKey(sourceId: key.sourceId, url: c.url), mangaUrl: key.url,
                               name: c.name.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Chapter",
                               number: c.number.flatMap { $0.isFinite ? $0 : nil }, scanlator: c.scanlator,
                               dateUpload: c.dateUpload.map { Date(timeIntervalSince1970: $0 / 1000) })
            }
            return (manga, chapters)
        }
    }

    public func pages(of chapter: ItemKey) async throws -> [Page] {
        try await perform(chapter.sourceId) { installed, source in
            let raw: [JSPageEntry]
            let base: URL
            if installed.manifest.engine == .paperback {
                raw = try await self.asyncCall(source, "pages", [chapter.url], as: [JSPageEntry].self)
                base = Self.baseURL(installed)
            } else {
                let response = try await self.fetch(installed, source, request: "pagesRequest", args: [chapter.url])
                raw = try await self.parse(source, "parsePages", response, as: [JSPageEntry].self)
                base = response.url
            }
            var pages: [Page] = []
            for entry in raw {
                guard let url = Self.resolve(entry.url, base: base) else { continue }
                pages.append(Page(index: pages.count, imageURL: url, headers: entry.headers ?? [:]))
            }
            return pages
        }
    }

    // MARK: Listings

    private func listing(_ id: SourceID, page: Int, latest: Bool) async throws -> SeriesListing {
        try await perform(id) { installed, source in
            if installed.manifest.engine == .paperback {
                let raw = try await self.asyncCall(source, latest ? "latest" : "popular", [page], as: JSSeriesPage.self)
                return Self.map(raw, sourceId: id, base: Self.baseURL(installed))
            }
            let request = latest ? "latestRequest" : "popularRequest"
            guard try await source.has(request, timeout: self.config.callTimeout) else {
                throw SourceError.unsupported("\(installed.manifest.name) has no \(latest ? "latest" : "popular") list.")
            }
            let response = try await self.fetch(installed, source, request: request, args: [page])
            let raw = try await self.parse(source, latest ? "parseLatest" : "parsePopular", response, as: JSSeriesPage.self)
            return Self.map(raw, sourceId: id, base: response.url)
        }
    }

    /// Paperback sources describe their own home page as a list of sections (Popular, Latest, ...).
    private func homeSections(_ id: SourceID) async throws -> [CatalogSectionData] {
        try await perform(id) { installed, source in
            let raw = try await self.asyncCall(source, "home", [], as: [JSHomeSection].self)
            let base = Self.baseURL(installed)
            return raw.map { sec in
                let listing = Self.map(JSSeriesPage(items: sec.items, hasNext: sec.hasNext), sourceId: id, base: base)
                return CatalogSectionData(title: sec.title, items: listing.items)
            }
        }
    }

    private func searchListing(_ id: SourceID, query: String) async throws -> SeriesListing {
        try await perform(id) { installed, source in
            if installed.manifest.engine == .paperback {
                let raw = try await self.asyncCall(source, "search", [query, 1], as: JSSeriesPage.self)
                return Self.map(raw, sourceId: id, base: Self.baseURL(installed))
            }
            let response = try await self.fetch(installed, source, request: "searchRequest",
                                                args: [query, 1, [String: Any]()])
            let raw = try await self.parse(source, "parseSearch", response, as: JSSeriesPage.self)
            return Self.map(raw, sourceId: id, base: response.url)
        }
    }

    private static func map(_ raw: JSSeriesPage, sourceId: SourceID, base: URL) -> SeriesListing {
        let items: [Manga] = raw.items.compactMap { s in
            let title = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.url.isEmpty, !title.isEmpty else { return nil }
            return Manga(key: ItemKey(sourceId: sourceId, url: s.url), title: title,
                         coverURL: resolve(s.cover, base: base), rating: s.rating)
        }
        return SeriesListing(items: items, hasNext: raw.hasNext ?? false)
    }

    // MARK: Core

    private func usableSources(in section: SourceKind) async throws -> [InstalledSource] {
        try await db.installedSources().filter {
            $0.enabled && $0.section == section && !$0.needsPermissionReview && $0.manifest.types.contains(.sourceProvider)
        }
    }

    private func installed(_ id: SourceID) async throws -> InstalledSource {
        guard let found = try await db.installedSources().first(where: { $0.id == id }) else { throw SourceError.notEnabled }
        return found
    }

    private func perform<T>(_ id: SourceID,
                            _ body: (InstalledSource, JSSource) async throws -> T) async throws -> T {
        let installed = try await installed(id)
        let source = try await load(installed)
        do {
            return try await body(installed, source)
        } catch SourceError.timeout {
            noteTimeout(id)
            throw SourceError.timeout
        } catch let error as SourceError {
            if let url = Self.challengeURL(for: error, installed: installed) {
                VerificationStore.shared.noteChallenge(sourceId: id, url: url)
                throw SourceError.challengeRequired(url)
            }
            throw error
        }
    }

    /// The page the person must open to pass a browser check, when `error` means "blocked by one".
    /// Covers our own detection, the marker carried across the script bridge, and the text Paperback sources
    /// throw themselves ("CLOUDFLARE BYPASS ERROR ...").
    private static func challengeURL(for error: SourceError, installed: InstalledSource) -> URL? {
        switch error {
        case .challengeRequired(let url):
            return url
        case .runtime(let message), .network(let message), .parse(let message):
            if let url = JSChallenge.url(in: message) { return url }
            guard ChallengeDetector.looksLikeChallengeMessage(message) else { return nil }
            let base = baseURL(installed)
            return base.host == "invalid.invalid" ? nil : base
        default:
            return nil
        }
    }

    // MARK: Verification

    private struct JSBypass: Decodable { var url: String?; var headers: [String: String]? }

    /// Where, and as which browser, the person should verify access to a source. Paperback sources can name
    /// their own page and User-Agent (`getCloudflareBypassRequestAsync`); otherwise the page that was blocked,
    /// or the site's home page, is used.
    public func verificationTarget(for id: SourceID) async throws -> VerificationTarget {
        let current = try await installed(id)
        var url: URL? = VerificationStore.shared.pendingChallenges()[id]
        var userAgent: String?

        if current.manifest.engine == .paperback, current.enabled, !current.needsPermissionReview,
           let source = try? await load(current),
           (try? await source.has("bypass", timeout: config.callTimeout)) == true,
           let raw = try? await source.callAsync("bypass", [], timeout: config.callTimeout),
           let bypass = try? JSONDecoder().decode(JSBypass.self, from: raw) {
            if let text = bypass.url, let candidate = URL(string: text), candidate.scheme == "https",
               let host = candidate.host, current.policy.allowsNetwork(to: host) {
                url = candidate
            }
            userAgent = bypass.headers?.first { $0.key.lowercased() == "user-agent" }?.value
        }

        let target = url ?? Self.baseURL(current)
        guard target.scheme == "https", let host = target.host, host != "invalid.invalid" else {
            throw SourceError.runtime("\(current.manifest.name) does not say which website to verify.")
        }
        let domain = VerificationStore.baseDomain(of: host)
        let agent = userAgent?.nonEmpty
            ?? VerificationStore.shared.session(forHost: host)?.userAgent
            ?? URLSessionHTTPClient.userAgent
        return VerificationTarget(url: target, userAgent: agent, domain: domain)
    }

    /// Drops everything cached for a source (its loaded script, cached pages and covers) and loads it again.
    public func clearCache(for id: SourceID) async {
        evict(id)
        URLCache.shared.removeAllCachedResponses()
        if let current = try? await installed(id), current.enabled, !current.needsPermissionReview {
            _ = try? await load(current)
        }
    }

    private func noteTimeout(_ id: SourceID) {
        cache[id] = nil                       // the context may still be spinning; never reuse it
        timeouts[id, default: 0] += 1
        if timeouts[id, default: 0] >= config.timeoutsBeforeDisable {
            timeouts[id] = 0
            imageGuard.remove(id)
            let db = self.db
            Task { try? await db.setSourceEnabled(id, false) }   // repeated hangs: switch the source off
        }
    }

    private func load(_ installed: InstalledSource) async throws -> JSSource {
        guard installed.enabled, !installed.needsPermissionReview else { throw SourceError.notEnabled }
        if let cached = cache[installed.id], cached.sha == installed.packageSHA256, !cached.source.poisoned {
            return cached.source
        }
        let data = try files.readPackage(installed.id)
        guard Hashing.sha256Hex(data) == installed.packageSHA256.lowercased() else {
            throw SourceError.runtime("The extension's files were modified after install. Remove it and install it again.")
        }
        guard let package = try? JSONDecoder().decode(ExtensionPackage.self, from: data),
              package.manifest == installed.manifest else {
            throw SourceError.runtime("The extension's files do not match what was approved. Reinstall it.")
        }
        let source = try JSSource(manifest: installed.manifest, executionLimit: config.executionLimit,
                                  fetch: makeFetchHandler(installed))
        try await source.boot(script: package.script, timeout: config.callTimeout)

        var headers: [String: String] = [:]
        if installed.manifest.engine == .native {
            if try await source.has("imageHeaders", timeout: config.callTimeout),
               let raw = try? await source.call("imageHeaders", [], timeout: config.callTimeout),
               let decoded = try? JSONDecoder().decode([String: String].self, from: raw) {
                headers = decoded
            }
        } else if let raw = try? await source.callAsync("imageHeaders", [], timeout: config.callTimeout),
                  let decoded = try? JSONDecoder().decode([String: String].self, from: raw) {
            headers = decoded
        }
        cache[installed.id] = Cached(source: source, sha: installed.packageSHA256)
        imageGuard.set(installed.id, policy: installed.policy, headers: headers)
        return source
    }

    /// Asks the script to describe a request, performs it under the permission policy, and returns the response.
    private func fetch(_ installed: InstalledSource, _ source: JSSource,
                       request method: String, args: [Any]) async throws -> Fetched {
        let raw = try await source.call(method, args, timeout: config.callTimeout)
        guard let req = try? JSONDecoder().decode(JSRequest.self, from: raw) else {
            throw SourceError.parse("\(method) must return { url, method?, headers?, body? }.")
        }
        guard let url = URL(string: req.url), url.scheme == "https", let host = url.host else {
            throw SourceError.parse("Request URLs must be absolute https URLs (got \(req.url)).")
        }
        let policy = installed.policy
        guard policy.allowsNetwork(to: host) else { throw SourceError.domainNotAllowed(host) }
        let httpMethod = (req.method ?? "GET").uppercased()
        guard httpMethod == "GET" || httpMethod == "POST" else {
            throw SourceError.parse("Only GET and POST are supported (got \(httpMethod)).")
        }

        await limiter.wait(for: installed.id)
        let result = try await http.send(
            HTTPRequestSpec(url: url, method: httpMethod, headers: req.headers ?? [:], body: req.body.map { Data($0.utf8) }),
            allowedHost: { policy.allowsNetwork(to: $0) },
            maxBytes: config.maxResponseBytes)

        let object: [String: Any] = [
            "status": result.status, "url": result.url.absoluteString,
            "headers": result.headers, "text": String(decoding: result.data, as: UTF8.self),
        ]
        if ChallengeDetector.isChallenge(status: result.status, headers: result.headers,
                                         body: object["text"] as? String ?? "") {
            throw SourceError.challengeRequired(result.url)
        }
        if try await source.has("isChallenge", timeout: config.callTimeout) {
            let verdict = try await source.call("isChallenge", [object], timeout: config.callTimeout)
            if String(decoding: verdict, as: UTF8.self) == "true" { throw SourceError.challengeRequired(result.url) }
        }
        guard (200..<300).contains(result.status) else {
            throw SourceError.network("HTTP \(result.status) from \(result.url.host ?? host).")
        }
        return Fetched(object: object, url: result.url)
    }

    private func parse<T: Decodable>(_ source: JSSource, _ method: String, _ fetched: Fetched, as type: T.Type) async throws -> T {
        let data = try await source.call(method, [fetched.object], timeout: config.callTimeout)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw SourceError.parse("\(method) returned data in an unexpected shape. (\(error.localizedDescription))") }
    }

    private func asyncCall<T: Decodable>(_ source: JSSource, _ method: String, _ args: [Any], as type: T.Type) async throws -> T {
        let data = try await source.callAsync(method, args, timeout: config.asyncTimeout)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw SourceError.parse("\(method) returned data in an unexpected shape. (\(error.localizedDescription))") }
    }

    private static func baseURL(_ installed: InstalledSource) -> URL {
        installed.manifest.homepage.flatMap { URL(string: $0) } ?? URL(string: "https://invalid.invalid")!
    }

    /// `host.fetch` for scripts that do their own networking. Same rules as the request/parse path:
    /// https only, hosts must pass the permission policy (also on redirects), GET/HEAD/POST, size and rate limits.
    private func makeFetchHandler(_ installed: InstalledSource) -> FetchHandler {
        let policy = installed.policy
        let id = installed.id
        let http = self.http
        let limiter = self.limiter
        let maxBytes = config.maxResponseBytes
        return { requestJSON in
            struct Req: Decodable { var url: String; var method: String?; var headers: [String: String]?; var body: String? }
            guard let req = try? JSONDecoder().decode(Req.self, from: Data(requestJSON.utf8)) else {
                throw SourceError.parse("host.fetch needs { url, method?, headers?, body? }.")
            }
            guard let url = URL(string: req.url), url.scheme == "https", let host = url.host else {
                throw SourceError.parse("Request URLs must be absolute https URLs (got \(req.url)).")
            }
            guard policy.allowsNetwork(to: host) else { throw SourceError.domainNotAllowed(host) }
            let method = (req.method ?? "GET").uppercased()
            guard ["GET", "HEAD", "POST"].contains(method) else {
                throw SourceError.parse("Only GET, HEAD and POST are supported (got \(method)).")
            }
            await limiter.wait(for: id)
            let result = try await http.send(
                HTTPRequestSpec(url: url, method: method, headers: req.headers ?? [:], body: req.body.map { Data($0.utf8) }),
                allowedHost: { policy.allowsNetwork(to: $0) }, maxBytes: maxBytes)
            let text = String(decoding: result.data, as: UTF8.self)
            if ChallengeDetector.isChallenge(status: result.status, headers: result.headers, body: text) {
                throw SourceError.challengeRequired(result.url)
            }
            let object: [String: Any] = ["status": result.status, "url": result.url.absoluteString,
                                         "headers": result.headers, "text": text]
            return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
    }

    static func resolve(_ string: String?, base: URL) -> URL? {
        guard let string, !string.isEmpty else { return nil }
        return URL(string: string, relativeTo: base)?.absoluteURL
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
