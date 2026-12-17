import XCTest
@testable import ReaderCore

final class ModelTests: XCTestCase {
    func testItemKeyIdentityIsSourceAndURL() {
        XCTAssertEqual(ItemKey(sourceId: "a", url: "/x"), ItemKey(sourceId: "a", url: "/x"))
        XCTAssertNotEqual(ItemKey(sourceId: "a", url: "/x"), ItemKey(sourceId: "b", url: "/x"))
    }

    func testManifestNormalizesDomainsAndRoundTrips() throws {
        let m = SourceManifest(id: "ex", name: "Ex", lang: "en", version: 1, kind: .manga,
                               domains: ["B.example.com", "a.example.com"])
        XCTAssertEqual(m.domains, ["a.example.com", "b.example.com"])
        let back = try JSONDecoder().decode(SourceManifest.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back, m)
    }
}
