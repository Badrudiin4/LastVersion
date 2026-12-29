import Foundation

/// What to do with a page whose panels could not be found with confidence.
public enum PanelFallbackMode: String, Codable, CaseIterable, Sendable {
    /// Show the page whole.
    case wholePage
    /// Walk down the page in screen-sized strips when the page is bigger than the screen (landscape phones, tall
    /// webtoon-style pages); show it whole when it already fits. Wide spreads are read one page at a time.
    case strips
    /// Two halves, with overlap: top and bottom, or left and right for a wide spread.
    case halves
    /// Four quarters, with overlap.
    case grid
}

/// Stand-in "panels" for pages without a trustworthy layout. They overlap a little so a speech balloon or a face
/// on the seam is never cut off.
public enum PanelFallback {
    public static func panels(mode: PanelFallbackMode, aspect: Double, viewWidth: Double, viewHeight: Double,
                              rightToLeft: Bool, overlap: Double = 0.1) -> [PanelRect] {
        guard aspect > 0, viewWidth > 0, viewHeight > 0 else { return [] }
        let isSpread = aspect >= 1.25
        switch mode {
        case .wholePage:
            return []
        case .halves:
            return isSpread ? sideBySide(rightToLeft: rightToLeft, overlap: overlap) : stacked(parts: 2, overlap: overlap)
        case .grid:
            let columns = sideBySide(rightToLeft: rightToLeft, overlap: overlap)
            let rows = stacked(parts: 2, overlap: overlap)
            return rows.flatMap { row in
                columns.map { column in PanelRect(x: column.x, y: row.y, width: column.width, height: row.height) }
            }
        case .strips:
            if isSpread { return sideBySide(rightToLeft: rightToLeft, overlap: overlap * 0.6) }
            return strips(aspect: aspect, viewWidth: viewWidth, viewHeight: viewHeight, overlap: overlap)
        }
    }

    /// Full-width bands, top to bottom, each as tall as the screen shows when the page is fitted to its width.
    /// Empty when the whole page already fits.
    private static func strips(aspect: Double, viewWidth: Double, viewHeight: Double, overlap: Double) -> [PanelRect] {
        // Where the page sits when shown aspect-fit.
        let imageWidth: Double, imageHeight: Double
        if aspect > viewWidth / viewHeight { imageWidth = viewWidth; imageHeight = viewWidth / aspect }
        else { imageHeight = viewHeight; imageWidth = viewHeight * aspect }
        let zoom = viewWidth / imageWidth                       // zoom that makes the page as wide as the screen
        guard zoom > 1.05 else { return [] }                    // already as wide as it can be
        let share = (viewHeight / zoom) / imageHeight           // how much of the page's height fits at that zoom
        guard share < 0.95 else { return [] }
        let step = share * (1 - overlap)
        let count = Int(((1 - share) / step).rounded(.up)) + 1
        return (0..<count).map { index in
            PanelRect(x: 0, y: min(Double(index) * step, 1 - share), width: 1, height: share)
        }
    }

    private static func stacked(parts: Int, overlap: Double) -> [PanelRect] {
        let share = 1 / (Double(parts) - Double(parts - 1) * overlap)
        let step = share * (1 - overlap)
        return (0..<parts).map { PanelRect(x: 0, y: min(Double($0) * step, 1 - share), width: 1, height: share) }
    }

    /// Left page and right page, in the order they are read.
    private static func sideBySide(rightToLeft: Bool, overlap: Double) -> [PanelRect] {
        let share = 1 / (2 - overlap)
        let left = PanelRect(x: 0, y: 0, width: share, height: 1)
        let right = PanelRect(x: 1 - share, y: 0, width: share, height: 1)
        return rightToLeft ? [right, left] : [left, right]
    }
}
