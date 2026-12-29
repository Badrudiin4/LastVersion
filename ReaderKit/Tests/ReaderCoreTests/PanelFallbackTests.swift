import XCTest
@testable import ReaderCore

final class PanelFallbackTests: XCTestCase {
    private let portraitPhone = (width: 390.0, height: 844.0)
    private let landscapePhone = (width: 844.0, height: 390.0)

    /// The pieces together cover the whole page, top to bottom (full-width bands) or side to side (full-height pages).
    private func covers(_ panels: [PanelRect]) -> Bool {
        guard !panels.isEmpty else { return false }
        let bands = panels.allSatisfy { $0.width > 0.9 }
        let sorted = panels.sorted { bands ? $0.y < $1.y : $0.x < $1.x }
        var reach = 0.0
        for panel in sorted {
            let start = bands ? panel.y : panel.x
            if start > reach + 0.0001 { return false }                  // a gap nobody would see
            reach = max(reach, start + (bands ? panel.height : panel.width))
        }
        return reach >= 0.9999
    }

    func testWholePageModeNeverSplits() {
        XCTAssertTrue(PanelFallback.panels(mode: .wholePage, aspect: 0.66, viewWidth: 844, viewHeight: 390, rightToLeft: false).isEmpty)
    }

    func testStripsLeavePagesThatFitAlone() {
        let p = PanelFallback.panels(mode: .strips, aspect: 0.66, viewWidth: portraitPhone.width, viewHeight: portraitPhone.height,
                                     rightToLeft: false)
        XCTAssertTrue(p.isEmpty, "a portrait page on a portrait phone is already as wide as the screen")
    }

    func testStripsWalkDownAPortraitPageOnALandscapePhone() {
        let p = PanelFallback.panels(mode: .strips, aspect: 0.66, viewWidth: landscapePhone.width, viewHeight: landscapePhone.height,
                                     rightToLeft: false)
        XCTAssertGreaterThanOrEqual(p.count, 3)
        XCTAssertTrue(p.allSatisfy { $0.x == 0 && $0.width == 1 })
        XCTAssertEqual(p.first?.y ?? 1, 0, accuracy: 0.0001)
        XCTAssertEqual((p.last?.y ?? 0) + (p.last?.height ?? 0), 1, accuracy: 0.0001)
        XCTAssertTrue(zip(p, p.dropFirst()).allSatisfy { $0.y < $1.y }, "top to bottom")
        XCTAssertTrue(zip(p, p.dropFirst()).allSatisfy { $0.y + $0.height > $1.y }, "neighbouring strips overlap")
        XCTAssertTrue(covers(p))
    }

    func testStripFramingFillsTheScreenWidth() {
        let strips = PanelFallback.panels(mode: .strips, aspect: 0.66, viewWidth: landscapePhone.width, viewHeight: landscapePhone.height,
                                          rightToLeft: false)
        let f = PanelGeometry.framing(for: strips[0], aspect: 0.66, viewWidth: landscapePhone.width, viewHeight: landscapePhone.height)
        // The page is 257 wide when fitted to the height; filling 844 takes about 3.3x, less the breathing room.
        XCTAssertEqual(f.zoom, 3.0, accuracy: 0.4)
    }

    func testVeryTallPagesAreWalkedInStrips() {
        let p = PanelFallback.panels(mode: .strips, aspect: 0.2, viewWidth: portraitPhone.width, viewHeight: portraitPhone.height,
                                     rightToLeft: false)
        XCTAssertGreaterThanOrEqual(p.count, 2)
        XCTAssertTrue(covers(p))
    }

    func testSpreadsAreReadAPageAtATime() {
        let ltr = PanelFallback.panels(mode: .strips, aspect: 1.5, viewWidth: portraitPhone.width, viewHeight: portraitPhone.height,
                                       rightToLeft: false)
        XCTAssertEqual(ltr.count, 2)
        XCTAssertLessThan(ltr[0].x, ltr[1].x)
        let rtl = PanelFallback.panels(mode: .strips, aspect: 1.5, viewWidth: portraitPhone.width, viewHeight: portraitPhone.height,
                                       rightToLeft: true)
        XCTAssertGreaterThan(rtl[0].x, rtl[1].x, "manga: right-hand page first")
        XCTAssertTrue(covers(ltr) && covers(rtl))
    }

    func testHalvesOverlapSoNothingOnTheSeamIsCut() {
        let h = PanelFallback.panels(mode: .halves, aspect: 0.66, viewWidth: 390, viewHeight: 844, rightToLeft: false)
        XCTAssertEqual(h.count, 2)
        XCTAssertLessThan(h[1].y, h[0].y + h[0].height, "the halves overlap")
        XCTAssertTrue(covers(h))
    }

    func testGridIsFourQuartersInReadingOrder() {
        let g = PanelFallback.panels(mode: .grid, aspect: 0.66, viewWidth: 390, viewHeight: 844, rightToLeft: false)
        XCTAssertEqual(g.count, 4)
        XCTAssertLessThan(g[0].x, g[1].x); XCTAssertEqual(g[0].y, g[1].y, accuracy: 0.0001)
        XCTAssertLessThan(g[0].y, g[2].y)
        let m = PanelFallback.panels(mode: .grid, aspect: 0.66, viewWidth: 390, viewHeight: 844, rightToLeft: true)
        XCTAssertGreaterThan(m[0].x, m[1].x, "manga reads each row from the right")
    }

    func testBadInput() {
        XCTAssertTrue(PanelFallback.panels(mode: .strips, aspect: 0, viewWidth: 390, viewHeight: 844, rightToLeft: false).isEmpty)
        XCTAssertTrue(PanelFallback.panels(mode: .grid, aspect: 0.66, viewWidth: 0, viewHeight: 844, rightToLeft: false).isEmpty)
    }
}
