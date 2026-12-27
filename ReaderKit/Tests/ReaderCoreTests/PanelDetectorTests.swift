import XCTest
@testable import ReaderCore

final class PanelDetectorTests: XCTestCase {
    private let width = 800, height = 1200
    private let margin = 0.03, gutter = 0.015

    /// A rectangle in page fractions: (x0, y0, x1, y1).
    private typealias Frame = (Double, Double, Double, Double)

    /// Draws a page: paper-coloured background, each frame filled with busy "artwork" (or a flat colour) and a
    /// 3 px border.
    private func page(_ frames: [Frame], paper: UInt8 = 255, border: UInt8 = 0, interior: UInt8? = nil) -> [UInt8] {
        var pixels = [UInt8](repeating: paper, count: width * height)
        var seed: UInt64 = 12345
        func noise() -> UInt8 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(40 + (seed >> 33) % 160)
        }
        for f in frames {
            let x0 = Int(f.0 * Double(width)), y0 = Int(f.1 * Double(height))
            let x1 = Int(f.2 * Double(width)), y1 = Int(f.3 * Double(height))
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let edge = x < x0 + 3 || x >= x1 - 3 || y < y0 + 3 || y >= y1 - 3
                    pixels[y * width + x] = edge ? border : (interior ?? noise())
                }
            }
        }
        return pixels
    }

    private func detect(_ pixels: [UInt8], rtl: Bool = false) -> [PanelRect] {
        PanelDetector.detect(luma: pixels, width: width, height: height, rightToLeft: rtl)
    }

    private func assertOrder(_ found: [PanelRect], _ expected: [Frame], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, file: file, line: line)
        for (panel, frame) in zip(found, expected) {
            XCTAssertEqual(panel.x, frame.0, accuracy: 0.03, file: file, line: line)
            XCTAssertEqual(panel.y, frame.1, accuracy: 0.03, file: file, line: line)
        }
    }

    private var grid: [Frame] {
        let m = margin, g = gutter
        return [(m, m, 0.5 - g / 2, 0.33 - g / 2), (0.5 + g / 2, m, 1 - m, 0.33 - g / 2),
                (m, 0.33 + g / 2, 0.5 - g / 2, 0.66 - g / 2), (0.5 + g / 2, 0.33 + g / 2, 1 - m, 0.66 - g / 2),
                (m, 0.66 + g / 2, 0.5 - g / 2, 1 - m), (0.5 + g / 2, 0.66 + g / 2, 1 - m, 1 - m)]
    }

    private var tallLeft: [Frame] {
        [(margin, margin, 0.45, 1 - margin), (0.45 + gutter, margin, 1 - margin, 0.5 - gutter / 2),
         (0.45 + gutter, 0.5 + gutter / 2, 1 - margin, 1 - margin)]
    }

    func testGridIsReadLeftToRightThenDown() {
        assertOrder(detect(page(grid)), grid)
    }

    func testMangaOrderReadsEachRowRightToLeft() {
        let g = grid
        assertOrder(detect(page(g), rtl: true), [g[1], g[0], g[3], g[2], g[5], g[4]])
    }

    func testTallPanelBesideTwoStackedOnes() {
        let t = tallLeft
        assertOrder(detect(page(t)), t)
        assertOrder(detect(page(t), rtl: true), [t[1], t[2], t[0]])
    }

    func testPanelsWithWhiteInteriorsAreNotShattered() {
        assertOrder(detect(page(grid, interior: 255)), grid)
    }

    func testBlackGuttersAreSupported() {
        assertOrder(detect(page(grid, paper: 0, border: 255)), grid)
    }

    func testCreamPaper() {
        assertOrder(detect(page(grid, paper: 232)), grid)
    }

    func testSplashPageHasNoPanels() {
        XCTAssertTrue(detect(page([(0, 0, 1, 1)])).isEmpty)
    }

    func testBlankOrTextPageHasNoPanels() {
        var pixels = [UInt8](repeating: 255, count: width * height)
        for y in 300..<320 { for x in 100..<700 { pixels[y * width + x] = 0 } }
        XCTAssertTrue(detect(pixels).isEmpty)
    }

    func testBalloonOverlappingAGutterDoesNotMergePanels() {
        var pixels = page(grid)
        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x - 400) / 110, dy = Double(y - 400) / 60
                let ix = Double(x - 400) / 105, iy = Double(y - 400) / 55
                if dx * dx + dy * dy <= 1 { pixels[y * width + x] = ix * ix + iy * iy <= 1 ? 255 : 0 }
            }
        }
        XCTAssertEqual(detect(pixels).count, 6)
    }

    func testBrightSkyInsideAPanelIsNotAGutter() {
        let frames: [Frame] = [(margin, margin, 1 - margin, 0.5 - gutter / 2), (margin, 0.5 + gutter / 2, 1 - margin, 1 - margin)]
        var pixels = page(frames)
        for y in 620..<700 { for x in 40..<760 { pixels[y * width + x] = 250 } }
        assertOrder(detect(pixels), frames)
    }

    func testRectsAreFractionsOfThePage() {
        let found = detect(page(grid))
        XCTAssertTrue(found.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x + $0.width <= 1.001 && $0.y + $0.height <= 1.001 })
    }

    func testTinyInputIsRejected() {
        XCTAssertTrue(PanelDetector.detect(luma: [0, 1, 2], width: 3, height: 1, rightToLeft: false).isEmpty)
    }
}
