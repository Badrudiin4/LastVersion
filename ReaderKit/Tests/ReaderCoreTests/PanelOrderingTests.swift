import XCTest
@testable import ReaderCore

final class PanelOrderingTests: XCTestCase {
    private func rects(_ frames: [Fixture.Frame]) -> [PanelRect] {
        frames.map { PanelRect(x: $0.0, y: $0.1, width: $0.2 - $0.0, height: $0.3 - $0.1) }
    }

    private func starts(_ panels: [PanelRect]) -> [[Double]] {
        panels.map { [($0.x * 100).rounded() / 100, ($0.y * 100).rounded() / 100] }
    }

    func testRowsTopToBottomLeftToRight() {
        let g = rects(Fixture.grid)
        XCTAssertEqual(PanelOrdering.sorted(Array(g.reversed()), rightToLeft: false), g)
    }

    func testMangaReadsEachRowRightToLeft() {
        let g = rects(Fixture.grid)
        XCTAssertEqual(PanelOrdering.sorted(g, rightToLeft: true), [g[1], g[0], g[3], g[2], g[5], g[4]])
    }

    func testTallPanelFirstThenItsNeighboursTopDown() {
        let t = rects(Fixture.tallLeft)
        XCTAssertEqual(PanelOrdering.sorted(Array(t.reversed()), rightToLeft: false), t)
        XCTAssertEqual(PanelOrdering.sorted(t, rightToLeft: true), [t[1], t[2], t[0]])
    }

    func testPinwheelFallsBackToRows() {
        let p = rects(Fixture.pinwheel)
        XCTAssertEqual(PanelOrdering.sorted(Array(p.reversed()), rightToLeft: false), p)
        XCTAssertEqual(PanelOrdering.sorted(p, rightToLeft: true), [p[1], p[0], p[3], p[2]])
    }

    func testStaggeredRows() {
        let s = rects(Fixture.staggered)
        XCTAssertEqual(PanelOrdering.sorted(Array(s.reversed()), rightToLeft: false), s)
        XCTAssertEqual(PanelOrdering.sorted(s, rightToLeft: true), [s[1], s[0], s[3], s[2], s[4]])
    }

    func testSmallVerticalOverlapStillCountsAsOneRow() {
        // Two panels in a row whose frames overlap by a hair, as hand-drawn boxes often do.
        let a = PanelRect(x: 0.05, y: 0.05, width: 0.4, height: 0.3)
        let b = PanelRect(x: 0.55, y: 0.04, width: 0.4, height: 0.32)
        XCTAssertEqual(PanelOrdering.sorted([b, a], rightToLeft: false), [a, b])
        XCTAssertEqual(PanelOrdering.sorted([a, b], rightToLeft: true), [b, a])
    }

    func testEmptyAndSingle() {
        XCTAssertEqual(PanelOrdering.sorted([], rightToLeft: false), [])
        let one = PanelRect(x: 0, y: 0, width: 1, height: 1)
        XCTAssertEqual(PanelOrdering.sorted([one], rightToLeft: true), [one])
    }

    func testOrderIsStableForTheSameInput() {
        let s = rects(Fixture.staggered)
        XCTAssertEqual(starts(PanelOrdering.sorted(s, rightToLeft: false)), starts(PanelOrdering.sorted(s, rightToLeft: false)))
    }
}
