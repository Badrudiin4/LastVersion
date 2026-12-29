import Foundation
@testable import ReaderCore

/// Synthetic comic pages for the panel tests: paper, framed "artwork" (noise), gutters between. No real
/// artwork is stored in the repository.
struct PageImage {
    var width: Int
    var height: Int
    var pixels: [UInt8]
}

enum Fixture {
    /// A rectangle in page fractions: (x0, y0, x1, y1).
    typealias Frame = (Double, Double, Double, Double)

    static let margin = 0.03
    static let gutter = 0.015

    /// Six panels in three rows.
    static var grid: [Frame] {
        let m = margin, g = gutter
        return [(m, m, 0.5 - g / 2, 0.33 - g / 2), (0.5 + g / 2, m, 1 - m, 0.33 - g / 2),
                (m, 0.33 + g / 2, 0.5 - g / 2, 0.66 - g / 2), (0.5 + g / 2, 0.33 + g / 2, 1 - m, 0.66 - g / 2),
                (m, 0.66 + g / 2, 0.5 - g / 2, 1 - m), (0.5 + g / 2, 0.66 + g / 2, 1 - m, 1 - m)]
    }

    /// A tall panel beside two stacked ones.
    static var tallLeft: [Frame] {
        [(margin, margin, 0.45, 1 - margin), (0.45 + gutter, margin, 1 - margin, 0.5 - gutter / 2),
         (0.45 + gutter, 0.5 + gutter / 2, 1 - margin, 1 - margin)]
    }

    /// A pinwheel: no straight line separates the panels.
    static var pinwheel: [Frame] {
        let m = margin, g = gutter
        return [(m, m, 0.62, 0.30), (0.62 + g, m, 1 - m, 0.62), (m, 0.30 + g, 0.38, 1 - m), (0.38 + g, 0.62 + g, 1 - m, 1 - m)]
    }

    /// Rows whose panels do not line up.
    static var staggered: [Frame] {
        let m = margin, g = gutter
        return [(m, m, 0.55, 0.30), (0.55 + g, m, 1 - m, 0.38), (m, 0.30 + g, 0.40, 0.70),
                (0.40 + g, 0.38 + g, 1 - m, 0.70), (m, 0.70 + g, 1 - m, 1 - m)]
    }

    /// Draws a page. `borderless` leaves the panels without a frame line; `interior` makes them a flat colour
    /// (white panels, for example) instead of busy artwork.
    static func page(width: Int = 480, height: Int = 720, frames: [Frame], paper: UInt8 = 255, border: UInt8 = 0,
                     interior: UInt8? = nil, borderless: Bool = false, art: ClosedRange<Int> = 40...199) -> PageImage {
        var pixels = [UInt8](repeating: paper, count: width * height)
        var state: UInt64 = 7
        func noise() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(art.lowerBound + Int((state >> 33) % UInt64(art.count)))
        }
        let line = max(2, Int((Double(width) * 0.0035).rounded()))
        for f in frames {
            let x0 = Int(f.0 * Double(width)), y0 = Int(f.1 * Double(height))
            let x1 = Int(f.2 * Double(width)), y1 = Int(f.3 * Double(height))
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let edge = !borderless && (x < x0 + line || x >= x1 - line || y < y0 + line || y >= y1 - line)
                    pixels[y * width + x] = edge ? border : (interior ?? noise())
                }
            }
        }
        return PageImage(width: width, height: height, pixels: pixels)
    }

    /// Two pages side by side, each laid out like `grid`.
    static func spread(width: Int = 960, height: Int = 720) -> PageImage {
        var frames: [Frame] = []
        for offset in [0.0, 0.5] {
            for f in grid { frames.append((offset + f.0 * 0.5, f.1, offset + f.2 * 0.5, f.3)) }
        }
        return page(width: width, height: height, frames: frames)
    }

    /// Two panels split by a diagonal band of paper.
    static func diagonal(width: Int = 480, height: Int = 720) -> PageImage {
        var image = page(width: width, height: height, frames: [(margin, margin, 1 - margin, 1 - margin)], borderless: true)
        for y in 0..<height {
            for x in 0..<width {
                let band = abs((Double(y) - 0.5 * Double(height)) - 0.25 * (Double(x) - 0.5 * Double(width)) * (Double(height) / Double(width)) * 2)
                if band < 0.012 * Double(height) { image.pixels[y * width + x] = 255 }
            }
        }
        return image
    }

    static func blank(width: Int = 480, height: Int = 720) -> PageImage {
        PageImage(width: width, height: height, pixels: [UInt8](repeating: 255, count: width * height))
    }

    /// Lines of text on white: nothing that looks like panels.
    static func textPage(width: Int = 480, height: Int = 720) -> PageImage {
        var image = blank(width: width, height: height)
        for top in stride(from: 60, to: 660, by: 24) {
            for y in top..<(top + 8) { for x in 48..<432 { image.pixels[y * width + x] = 30 } }
        }
        return image
    }

    /// A speech balloon drawn across the crossing of two gutters.
    static func withBalloon(_ base: PageImage) -> PageImage {
        var image = base
        let cx = Double(base.width) / 2, cy = Double(base.height) / 3
        for y in 0..<base.height {
            for x in 0..<base.width {
                let dx = (Double(x) - cx) / 66, dy = (Double(y) - cy) / 36
                let ix = (Double(x) - cx) / 63, iy = (Double(y) - cy) / 33
                if dx * dx + dy * dy <= 1 { image.pixels[y * base.width + x] = ix * ix + iy * iy <= 1 ? 255 : 0 }
            }
        }
        return image
    }
}

extension PanelDetector {
    static func analyse(_ image: PageImage, rtl: Bool = false) -> PanelAnalysis {
        analyse(luma: image.pixels, width: image.width, height: image.height, rightToLeft: rtl)
    }
}
