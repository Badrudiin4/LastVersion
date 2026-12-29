import XCTest
@testable import ReaderCore

final class PanelDetectorTests: XCTestCase {
    private typealias Frame = Fixture.Frame

    /// The panels start where the frames do, in this order.
    private func assertOrder(_ analysis: PanelAnalysis, _ expected: [Frame], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(analysis.panels.count, expected.count, "panel count", file: file, line: line)
        for (panel, frame) in zip(analysis.panels, expected) {
            XCTAssertEqual(panel.x, frame.0, accuracy: 0.04, file: file, line: line)
            XCTAssertEqual(panel.y, frame.1, accuracy: 0.04, file: file, line: line)
        }
    }

    private func assertSure(_ analysis: PanelAnalysis, _ mode: PanelMode? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(analysis.isReliable, "confidence \(analysis.confidence)", file: file, line: line)
        if let mode { XCTAssertEqual(analysis.mode, mode, file: file, line: line) }
    }

    // MARK: Layouts that straight cuts can read

    func testGridIsReadLeftToRightThenDown() {
        let a = PanelDetector.analyse(Fixture.page(frames: Fixture.grid))
        assertSure(a, .gutters); assertOrder(a, Fixture.grid)
    }

    func testMangaOrderReadsEachRowRightToLeft() {
        let g = Fixture.grid
        let a = PanelDetector.analyse(Fixture.page(frames: g), rtl: true)
        assertSure(a, .gutters); assertOrder(a, [g[1], g[0], g[3], g[2], g[5], g[4]])
    }

    func testTallPanelBesideTwoStackedOnes() {
        let t = Fixture.tallLeft
        assertOrder(PanelDetector.analyse(Fixture.page(frames: t)), t)
        assertOrder(PanelDetector.analyse(Fixture.page(frames: t), rtl: true), [t[1], t[2], t[0]])
    }

    func testBorderlessPanels() {
        let a = PanelDetector.analyse(Fixture.page(frames: Fixture.grid, borderless: true))
        assertSure(a); assertOrder(a, Fixture.grid)
    }

    func testWhiteInteriorsAreNotShattered() {
        let a = PanelDetector.analyse(Fixture.page(frames: Fixture.grid, interior: 255))
        assertSure(a); assertOrder(a, Fixture.grid)
    }

    func testBlackPaperAndYellowedPaper() {
        assertOrder(PanelDetector.analyse(Fixture.page(frames: Fixture.grid, paper: 0, border: 255)), Fixture.grid)
        // Aged paper is well below pure white, and the art is darker still.
        assertOrder(PanelDetector.analyse(Fixture.page(frames: Fixture.grid, paper: 195, art: 20...150)), Fixture.grid)
    }

    func testBalloonOverTheCrossingOfTwoGuttersStillGivesSixPanels() {
        let a = PanelDetector.analyse(Fixture.withBalloon(Fixture.page(frames: Fixture.grid)))
        assertSure(a); XCTAssertEqual(a.panels.count, 6)
    }

    func testBrightSkyInsideAPanelIsNotAGutter() {
        let m = Fixture.margin, g = Fixture.gutter
        let frames: [Frame] = [(m, m, 1 - m, 0.5 - g / 2), (m, 0.5 + g / 2, 1 - m, 1 - m)]
        var image = Fixture.page(frames: frames)
        for y in 372..<420 { for x in 24..<456 { image.pixels[y * image.width + x] = 250 } }
        assertOrder(PanelDetector.analyse(image), frames)
    }

    // MARK: Layouts without straight cuts

    func testPinwheelIsFoundAsShapesAndReadInBothDirections() {
        let p = Fixture.pinwheel
        let ltr = PanelDetector.analyse(Fixture.page(frames: p))
        assertSure(ltr, .components); assertOrder(ltr, p)
        assertOrder(PanelDetector.analyse(Fixture.page(frames: p), rtl: true), [p[1], p[0], p[3], p[2]])
    }

    func testStaggeredRowsAreReadRowByRow() {
        let s = Fixture.staggered
        let ltr = PanelDetector.analyse(Fixture.page(frames: s))
        assertSure(ltr, .components); assertOrder(ltr, s)
        assertOrder(PanelDetector.analyse(Fixture.page(frames: s), rtl: true), [s[1], s[0], s[3], s[2], s[4]])
    }

    func testDiagonalGutterIsNeverAConfidentWrongAnswer() {
        let a = PanelDetector.analyse(Fixture.diagonal())
        XCTAssertTrue(!a.isReliable || a.panels.count == 2, "mode \(a.mode) confidence \(a.confidence) panels \(a.panels.count)")
    }

    // MARK: Pages that are not a panel layout

    func testSplashPageIsWholeAndSure() {
        let a = PanelDetector.analyse(Fixture.page(frames: [(0, 0, 1, 1)]))
        assertSure(a, .wholePage); XCTAssertTrue(a.panels.isEmpty)
    }

    func testBlankPage() {
        let a = PanelDetector.analyse(Fixture.blank())
        XCTAssertEqual(a.mode, .blank); XCTAssertTrue(a.isBlank)
    }

    func testTextPageGivesNoPanelsAndIsNotTrusted() {
        let a = PanelDetector.analyse(Fixture.textPage())
        XCTAssertEqual(a.mode, .wholePage)
        XCTAssertFalse(a.hasUsablePanels)
        XCTAssertFalse(a.isReliable, "gutter-like paper inside the art means the layout was not understood")
    }

    // MARK: Two pages side by side

    func testSpreadIsReadOnePageAtATime() {
        let image = Fixture.spread()
        let ltr = PanelDetector.analyse(image)
        XCTAssertEqual(ltr.mode, .spread); XCTAssertEqual(ltr.panels.count, 12)
        XCTAssertTrue(ltr.panels.prefix(6).allSatisfy { $0.x < 0.52 })
        XCTAssertTrue(ltr.panels.suffix(6).allSatisfy { $0.x > 0.48 })

        let rtl = PanelDetector.analyse(image, rtl: true)
        XCTAssertEqual(rtl.mode, .spread); XCTAssertEqual(rtl.panels.count, 12)
        XCTAssertTrue(rtl.panels.prefix(6).allSatisfy { $0.x > 0.48 }, "manga: the right-hand page first")
        XCTAssertTrue(rtl.panels.suffix(6).allSatisfy { $0.x < 0.52 })
    }

    func testSpreadWithOneSplashPage() {
        let a = PanelDetector.analyse(Fixture.page(width: 960, height: 720, frames: [(0, 0, 1, 1)]), rtl: true)
        XCTAssertTrue(a.isReliable)
        XCTAssertLessThanOrEqual(a.panels.count, 2)
    }

    // MARK: Details of the contract

    func testDetectReturnsPanelsOnlyWhenSure() {
        let sure = Fixture.page(frames: Fixture.grid)
        XCTAssertEqual(PanelDetector.detect(luma: sure.pixels, width: sure.width, height: sure.height, rightToLeft: false).count, 6)
        let unsure = Fixture.textPage()
        XCTAssertTrue(PanelDetector.detect(luma: unsure.pixels, width: unsure.width, height: unsure.height, rightToLeft: false).isEmpty)
    }

    func testRectsAreFractionsOfThePage() {
        let a = PanelDetector.analyse(Fixture.page(frames: Fixture.grid))
        XCTAssertTrue(a.panels.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x + $0.width <= 1.001 && $0.y + $0.height <= 1.001 })
    }

    func testTinyInputIsRejected() {
        let a = PanelDetector.analyse(luma: [0, 1, 2], width: 3, height: 1, rightToLeft: false)
        XCTAssertFalse(a.hasUsablePanels)
    }
}
