import XCTest
import GRDB
import ReaderCore
@testable import ReaderPersistence

final class PersistenceTests: XCTestCase {
    var db: AppDatabase!
    let manifest = SourceManifest(id: "ex", name: "Example", lang: "en", version: 1,
                                  kind: .manga, domains: ["example.com"])

    override func setUp() async throws {
        db = try AppDatabase.inMemory()
        try await db.installSource(manifest, packageSHA256: "aa")
    }

    private func key(_ url: String) -> ItemKey { ItemKey(sourceId: "ex", url: url) }
    private func chapter(_ url: String, of manga: String = "/m/1") -> Chapter {
        Chapter(key: key(url), mangaUrl: manga, name: url)
    }

    func testInstallIsDisabledByDefault() async throws {
        let s = try await db.installedSources()
        XCTAssertEqual(s.count, 1)
        XCTAssertFalse(s[0].enabled)
    }

    func testUpdateKeepsEnabledOnlyWhenDomainsUnchanged() async throws {
        try await db.setSourceEnabled("ex", true)
        var v2 = manifest; v2.version = 2
        try await db.installSource(v2, packageSHA256: "bb")
        var s = try await db.installedSources()
        XCTAssertTrue(s[0].enabled)

        let v3 = SourceManifest(id: "ex", name: "Example", lang: "en", version: 3,
                                kind: .manga, domains: ["example.com", "evil.test"])
        try await db.installSource(v3, packageSHA256: "cc")
        s = try await db.installedSources()
        XCTAssertFalse(s[0].enabled, "changed domains must force re-approval")
    }

    func testCompositeKeyUpsertKeepsOneRowAndLibraryFlag() async throws {
        let k = key("/m/1")
        try await db.upsertManga(Manga(key: k, title: "One", author: "A", genres: ["x"], status: .ongoing))
        try await db.setInLibrary(k, true)
        // Sparse refresh (e.g. from a search listing) must not erase details or library membership.
        try await db.upsertManga(Manga(key: k, title: "One (renamed)"))
        let m = try await db.manga(k)
        XCTAssertEqual(m?.title, "One (renamed)")
        XCTAssertEqual(m?.author, "A")
        XCTAssertEqual(m?.genres, ["x"])
        XCTAssertEqual(m?.status, .ongoing)
        let lib = try await db.libraryEntries()
        XCTAssertEqual(lib.count, 1)

        // Same url under another source is a different manga.
        var other = manifest; other = SourceManifest(id: "ex2", name: "Two", lang: "en", version: 1,
                                                     kind: .manga, domains: ["two.test"])
        try await db.installSource(other, packageSHA256: "dd")
        try await db.upsertManga(Manga(key: ItemKey(sourceId: "ex2", url: "/m/1"), title: "Other"))
        let again = try await db.manga(k)
        XCTAssertEqual(again?.title, "One (renamed)")
    }

    func testSyncChaptersReportsNewOnlyAfterFirstSyncAndKeepsProgress() async throws {
        let k = key("/m/1")
        try await db.upsertManga(Manga(key: k, title: "One"))

        let first = try await db.syncChapters(of: k, with: [chapter("/c/2"), chapter("/c/1")])
        XCTAssertTrue(first.isEmpty)

        try await db.saveReadingProgress(chapter: key("/c/1"), pageIndex: 9, pageCount: 10)

        let second = try await db.syncChapters(of: k, with: [chapter("/c/3"), chapter("/c/2")]) // /c/1 pruned
        XCTAssertEqual(second, [key("/c/3")])

        let all = try await db.chapters(of: k)
        XCTAssertEqual(Set(all.map(\.key.url)), ["/c/1", "/c/2", "/c/3"], "pruned chapters are kept")
        let progress = try await db.readingProgress(chapter: key("/c/1"))
        XCTAssertEqual(progress?.completed, true)
    }

    func testCompletedIsSticky() async throws {
        let k = key("/m/1")
        try await db.upsertManga(Manga(key: k, title: "One"))
        try await db.syncChapters(of: k, with: [chapter("/c/1")])
        try await db.saveReadingProgress(chapter: key("/c/1"), pageIndex: 9, pageCount: 10)
        try await db.saveReadingProgress(chapter: key("/c/1"), pageIndex: 2, pageCount: 10)
        let p = try await db.readingProgress(chapter: key("/c/1"))
        XCTAssertEqual(p?.pageIndex, 2)
        XCTAssertEqual(p?.completed, true)
    }

    func testUnreadCountInLibrary() async throws {
        let k = key("/m/1")
        try await db.upsertManga(Manga(key: k, title: "One"))
        try await db.setInLibrary(k, true)
        try await db.syncChapters(of: k, with: [chapter("/c/2"), chapter("/c/1")])
        try await db.saveReadingProgress(chapter: key("/c/1"), pageIndex: 4, pageCount: 5)
        let lib = try await db.libraryEntries()
        XCTAssertEqual(lib.first?.unreadCount, 1)
    }

    func testRemoveSourceCascades() async throws {
        let k = key("/m/1")
        try await db.upsertManga(Manga(key: k, title: "One"))
        try await db.syncChapters(of: k, with: [chapter("/c/1")])
        try await db.saveReadingProgress(chapter: key("/c/1"), pageIndex: 1, pageCount: 5)
        try await db.removeSource("ex")
        let counts: [Int] = try await db.reader.read { db in
            try ["manga", "chapter", "chapterProgress"].map {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1
            }
        }
        XCTAssertEqual(counts, [0, 0, 0])
    }
}

final class ActivityTests: XCTestCase {
    var db: AppDatabase!
    let k = ItemKey(sourceId: "ex", url: "/m/1")

    override func setUp() async throws {
        db = try AppDatabase.inMemory()
        try await db.installSource(SourceManifest(id: "ex", name: "Ex", lang: "en", version: 1,
                                                  kind: .comic, domains: ["example.com"]), packageSHA256: "aa")
        try await db.upsertManga(Manga(key: k, title: "One"))
        try await db.syncChapters(of: k, with: [
            Chapter(key: ItemKey(sourceId: "ex", url: "/c/1"), mangaUrl: "/m/1", name: "Issue 1"),
            Chapter(key: ItemKey(sourceId: "ex", url: "/c/2"), mangaUrl: "/m/1", name: "Issue 2")])
    }

    func testHistoryKeepsNewestChapterPerSeriesAndFiltersByKind() async throws {
        let t0 = Date(timeIntervalSince1970: 1_000), t1 = Date(timeIntervalSince1970: 2_000)
        try await db.saveReadingProgress(chapter: ItemKey(sourceId: "ex", url: "/c/1"), pageIndex: 3, pageCount: 10, now: t0)
        try await db.saveReadingProgress(chapter: ItemKey(sourceId: "ex", url: "/c/2"), pageIndex: 1, pageCount: 10, now: t1)
        let comics = try await db.readingHistory(kind: .comic)
        XCTAssertEqual(comics.count, 1)
        XCTAssertEqual(comics.first?.chapterName, "Issue 2")
        let manga = try await db.readingHistory(kind: .manga)
        XCTAssertTrue(manga.isEmpty)
    }

    func testStatsCountTimeChaptersAndFavorite() async throws {
        let now = Date()
        try await db.addReadingTime(manga: k, seconds: 600, now: now)
        try await db.saveReadingProgress(chapter: ItemKey(sourceId: "ex", url: "/c/1"), pageIndex: 9, pageCount: 10, now: now)
        // finishing the same chapter again must not double count
        try await db.saveReadingProgress(chapter: ItemKey(sourceId: "ex", url: "/c/1"), pageIndex: 9, pageCount: 10, now: now)
        let s = try await db.readingStats(kind: nil, today: now)
        XCTAssertEqual(s.totalSeconds, 600)
        XCTAssertEqual(s.chaptersRead, 1)
        XCTAssertEqual(s.daysActive, 1)
        XCTAssertEqual(s.currentStreak, 1)
        XCTAssertEqual(s.favorite?.manga.title, "One")
    }

    func testStreaks() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 17))!
        let days: Set<String> = ["2026-12-14", "2026-12-15", "2026-12-16", "2026-12-01", "2026-12-02"]
        let r = AppDatabase.streaks(days: days, today: today, calendar: cal)
        XCTAssertEqual(r.current, 3)   // today empty, counts back from yesterday
        XCTAssertEqual(r.longest, 3)
    }

    func testCategoriesFilterLibrary() async throws {
        try await db.setInLibrary(k, true)
        let id = try await db.createCategory(name: "Favourites")
        try await db.setCategories(of: k, to: [id])
        let cats = try await db.categories(kind: .comic)
        XCTAssertEqual(cats.first?.count, 1)
        let inCat = try await db.libraryEntries(kind: .comic, categoryId: id)
        XCTAssertEqual(inCat.count, 1)
        let wrongKind = try await db.libraryEntries(kind: .manga, categoryId: id)
        XCTAssertTrue(wrongKind.isEmpty)
    }
}
