import XCTest
@testable import ReaderCore

final class PanelGeometryTests: XCTestCase {
    func testQuarterPanelZoomsToFillTheScreen() {
        // A 400x600 screen showing a page of the same shape: the top-left quarter.
        let panel = PanelRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let f = PanelGeometry.framing(for: panel, aspect: 400.0 / 600.0, viewWidth: 400, viewHeight: 600)
        XCTAssertEqual(f.zoom, 1 / (0.5 * 1.08), accuracy: 0.001)
        // Its centre is at (100, 150); the screen centre is (200, 300).
        XCTAssertEqual(f.panX, (200 - 100) * f.zoom, accuracy: 0.001)
        XCTAssertEqual(f.panY, (300 - 150) * f.zoom, accuracy: 0.001)
    }

    func testWholePagePanelNeedsNoZoom() {
        let panel = PanelRect(x: 0, y: 0, width: 1, height: 1)
        XCTAssertEqual(PanelGeometry.framing(for: panel, aspect: 0.66, viewWidth: 400, viewHeight: 700), .wholePage)
    }

    func testLetterboxedPageIsMeasuredFromWhereItIsDrawn() {
        // A wide page on a tall screen leaves bars above and below. The bottom half of the page is the
        // lower half of the picture, not of the screen.
        let panel = PanelRect(x: 0, y: 0.5, width: 1, height: 0.5)
        let f = PanelGeometry.framing(for: panel, aspect: 2, viewWidth: 400, viewHeight: 800)   // picture 400x200, at y 300...500
        XCTAssertEqual(f, .wholePage, "a panel as wide as the picture cannot be made any bigger")
        let tall = PanelRect(x: 0, y: 0.5, width: 0.4, height: 0.5)
        let g = PanelGeometry.framing(for: tall, aspect: 2, viewWidth: 400, viewHeight: 800)
        XCTAssertGreaterThan(g.zoom, 2)
        // The panel's centre is at y = 300 + 0.75 * 200 = 450, below the screen's centre at 400.
        XCTAssertEqual(g.panY, -(450 - 400) * g.zoom, accuracy: 0.001)
    }

    func testZoomIsCapped() {
        let tiny = PanelRect(x: 0.4, y: 0.4, width: 0.05, height: 0.05)
        XCTAssertEqual(PanelGeometry.framing(for: tiny, aspect: 0.7, viewWidth: 400, viewHeight: 600).zoom, 8, accuracy: 0.0001)
    }

    func testBadInputFallsBackToTheWholePage() {
        let panel = PanelRect(x: 0, y: 0, width: 0.5, height: 0.5)
        XCTAssertEqual(PanelGeometry.framing(for: panel, aspect: 0, viewWidth: 400, viewHeight: 600), .wholePage)
        XCTAssertEqual(PanelGeometry.framing(for: panel, aspect: 1, viewWidth: 0, viewHeight: 600), .wholePage)
    }
}
