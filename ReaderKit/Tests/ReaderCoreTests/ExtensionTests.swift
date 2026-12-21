import XCTest
@testable import ReaderCore

final class ExtensionTests: XCTestCase {
    private func manifest(types: [ExtensionType] = [.sourceProvider],
                          permissions: [ExtensionPermission]? = nil,
                          domains: [String] = ["example.com"]) -> SourceManifest {
        SourceManifest(id: "ex", name: "Ex", lang: "en", version: 1, kind: .comic,
                       domains: domains, types: types, permissions: permissions)
    }

    func testDefaultPermissionIsNetworkWhenDomainsDeclared() {
        XCTAssertEqual(manifest().permissions, [.network])
        XCTAssertEqual(manifest(domains: []).permissions, [])
    }

    func testValidationRejectsPermissionsOutsideTheDeclaredTypes() {
        let m = manifest(types: [.readerEnhancement], permissions: [.network], domains: [])
        XCTAssertFalse(m.validate().isEmpty)
        XCTAssertTrue(manifest(types: [.authSync], permissions: [.network, .credentials, .writeProgress]).validate().isEmpty)
    }

    func testValidationRejectsDangerousDomains() {
        for bad in ["*", "*.com", "localhost", "192.168.1.5", "intranet.local", "a.com/path", "a.com:8080"] {
            XCTAssertFalse(manifest(domains: [bad]).validate().isEmpty, "\(bad) should be rejected")
        }
        XCTAssertTrue(manifest(domains: ["example.com", "*.cdn.example.com"]).validate().isEmpty)
    }

    func testPolicyNeedsDeclarationAndGrant() {
        let m = manifest()
        XCTAssertFalse(PermissionPolicy(manifest: m, granted: []).allowsNetwork(to: "example.com"))
        let p = PermissionPolicy(manifest: m, granted: [.network, .credentials])
        XCTAssertTrue(p.allowsNetwork(to: "example.com"))
        XCTAssertFalse(p.allowsNetwork(to: "evil.test"))
        XCTAssertFalse(p.allows(.credentials), "granted but never declared")
    }

    func testWildcardMatching() {
        XCTAssertTrue(PermissionPolicy.matches(host: "cdn.example.com", patterns: ["*.example.com"]))
        XCTAssertTrue(PermissionPolicy.matches(host: "example.com", patterns: ["*.example.com"]))
        XCTAssertFalse(PermissionPolicy.matches(host: "badexample.com", patterns: ["*.example.com"]))
        XCTAssertFalse(PermissionPolicy.matches(host: "example.com.evil.test", patterns: ["example.com"]))
    }

    func testOldManifestWithoutNewFieldsStillDecodes() throws {
        let json = #"{"id":"a","name":"A","lang":"en","version":2,"kind":"manga","domains":["a.com"]}"#
        let m = try JSONDecoder().decode(SourceManifest.self, from: Data(json.utf8))
        XCTAssertEqual(m.types, [.sourceProvider])
        XCTAssertEqual(m.permissions, [.network])
    }
}

final class ReaderSettingsTests: XCTestCase {
    func testSpreadsDoubleWithCoverAlone() {
        XCTAssertEqual(SpreadBuilder.spreads(pageCount: 6, layout: .double, firstAlone: true),
                       [[0], [1, 2], [3, 4], [5]])
        XCTAssertEqual(SpreadBuilder.spreads(pageCount: 5, layout: .double, firstAlone: false),
                       [[0, 1], [2, 3], [4]])
        XCTAssertEqual(SpreadBuilder.spreads(pageCount: 3, layout: .single, firstAlone: true), [[0], [1], [2]])
        XCTAssertEqual(SpreadBuilder.spreadIndex(containing: 4, in: [[0], [1, 2], [3, 4], [5]]), 2)
    }

    func testPresetsKeepPanelPreferences() {
        var s = ReaderSettings.defaults(for: .manga)
        s.panels.showScrubber = false
        let w = s.applying(.webtoon)
        XCTAssertEqual(w.layout, .continuous)
        XCTAssertEqual(w.axis, .vertical)
        XCTAssertFalse(w.panels.showScrubber)
        XCTAssertTrue(w.matches(.webtoon))
        XCTAssertTrue(ReaderSettings.defaults(for: .manga).matches(.manga))
        XCTAssertTrue(ReaderSettings.defaults(for: .comic).matches(.comic))
    }

    func testSettingsRoundTripThroughJSON() throws {
        var s = ReaderSettings()
        s.layout = .double; s.axis = .vertical; s.panels.scrubberPosition = .top
        let back = try JSONDecoder().decode(ReaderSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }
}

final class ChapterListTests: XCTestCase {
    private func row(_ n: Double?, _ pos: Int, read: Bool = false, date: TimeInterval? = nil,
                     name: String? = nil, dl: DownloadState? = nil) -> ChapterRow {
        ChapterRow(chapter: Chapter(key: ItemKey(sourceId: "s", url: "/c/\(pos)"), mangaUrl: "/m",
                                    name: name ?? "Chapter \(n.map { String(Int($0)) } ?? "?")",
                                    number: n, dateUpload: date.map { Date(timeIntervalSince1970: $0) }),
                   position: pos, isRead: read, downloadState: dl)
    }
    // A newest-first source: position 0 is the latest chapter.
    private var rows: [ChapterRow] { [row(3, 0), row(2, 1, read: true), row(1, 2, read: true, dl: .done)] }

    func testSortByNumberBothWays() {
        XCTAssertEqual(ChapterListOptions(sort: .number, ascending: true).apply(rows).map(\.numberLabel), ["1", "2", "3"])
        XCTAssertEqual(ChapterListOptions(sort: .number, ascending: false).apply(rows).map(\.numberLabel), ["3", "2", "1"])
    }

    func testSortByDateAndSource() {
        let r = [row(1, 0, date: 300), row(2, 1, date: 100), row(3, 2, date: 200)]
        XCTAssertEqual(ChapterListOptions(sort: .date, ascending: true).apply(r).map(\.position), [1, 2, 0])
        XCTAssertEqual(ChapterListOptions(sort: .source, ascending: true).apply(r).map(\.position), [0, 1, 2])
        XCTAssertEqual(ChapterListOptions(sort: .source, ascending: false).apply(r).map(\.position), [2, 1, 0])
    }

    func testFilters() {
        XCTAssertEqual(ChapterListOptions(filter: .unread).apply(rows).count, 1)
        XCTAssertEqual(ChapterListOptions(filter: .read).apply(rows).count, 2)
        XCTAssertEqual(ChapterListOptions(filter: .downloaded).apply(rows).map(\.numberLabel), ["1"])
    }

    func testSearchMatchesNameOrNumber() {
        let r = [row(12, 0, name: "The Long Night"), row(120, 1), row(5, 2)]
        XCTAssertEqual(ChapterListOptions(query: "night").apply(r).count, 1)
        XCTAssertEqual(ChapterListOptions(query: "12").apply(r).count, 2)
    }

    func testReadingOrderHandlesMissingNumbersDeterministically() {
        let r = [row(nil, 0), row(nil, 1), row(nil, 2)]
        XCTAssertEqual(ChapterListOptions.readingOrder(r).map(\.position), [2, 1, 0])
    }
}

final class CompatibilityEngineTests: XCTestCase {
    func testWildcardDomainOnlyForCompatibilityEngines() {
        let compat = SourceManifest(id: "paperback.a", name: "M", lang: "en", version: 1, kind: .manga,
                                    domains: ["*"], types: [.sourceProvider], permissions: [.network], engine: .paperback)
        XCTAssertTrue(compat.validate().isEmpty, "\(compat.validate())")
        let native = SourceManifest(id: "x", name: "X", lang: "en", version: 1, kind: .manga, domains: ["*"])
        XCTAssertFalse(native.validate().isEmpty)
        let sneaky = SourceManifest(id: "paperback.b", name: "M", lang: "en", version: 1, kind: .manga, domains: ["*"],
                                    types: [.sourceProvider, .authSync], permissions: [.network, .credentials], engine: .paperback)
        XCTAssertFalse(sneaky.validate().isEmpty, "compatibility engines may only be network source providers")
    }

    func testWildcardPolicyBlocksLocalAndLiteralAddresses() {
        let m = SourceManifest(id: "paperback.a", name: "M", lang: "en", version: 1, kind: .manga, domains: ["*"],
                               types: [.sourceProvider], permissions: [.network], engine: .paperback)
        let p = PermissionPolicy(manifest: m, granted: [.network])
        XCTAssertTrue(p.allowsNetwork(to: "cdn.somewhere.example"))
        for bad in ["127.0.0.1", "192.168.0.5", "10.0.0.1", "localhost", "printer.local", "[::1]", "::1"] {
            XCTAssertFalse(p.allowsNetwork(to: bad), bad)
        }
    }
}
