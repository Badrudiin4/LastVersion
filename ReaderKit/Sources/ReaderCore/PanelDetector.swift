import Foundation

/// A comic panel as a fraction of its page: origin at the top left, every value in 0...1.
public struct PanelRect: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
}

/// Finds the panels of a comic or manga page by looking for the gutters between them, the way a person
/// would: strips of page-coloured paper that run all the way across (or down) a region split it in two, and
/// each part is split again until nothing more separates. Order comes out in reading order.
///
/// It needs no image library: hand it the page as 8-bit greyscale, downsized to roughly 600 to 800 pixels on
/// its longest side. It returns an empty list for pages without a panel layout (splash pages, text pages,
/// full-bleed art), so callers can fall back to showing the whole page.
public enum PanelDetector {
    /// Share of a row or column that may be "ink" and still count as an empty gutter line.
    private static let strictTolerance = 0.0025
    /// Used only when a strict pass finds nothing, and only for gutters bordered by dark panel edges.
    private static let looseTolerance = 0.08

    /// - Parameters:
    ///   - luma: `width * height` bytes, row by row, 0 = black, 255 = white.
    ///   - rightToLeft: manga order, so columns are visited right to left.
    public static func detect(luma: [UInt8], width: Int, height: Int, rightToLeft: Bool) -> [PanelRect] {
        guard width >= 32, height >= 32, luma.count >= width * height else { return [] }
        // Gutters are usually white paper; some books use black. Try white first.
        for lightPaper in [true, false] {
            let ink = luma.map { lightPaper ? $0 < 215 : $0 > 45 }     // true where the pixel is not paper
            let scan = Scan(luma: luma, ink: ink, width: width, height: height, rightToLeft: rightToLeft)
            var found: [Box] = []
            scan.cut(Box(x0: 0, y0: 0, x1: width, y1: height), depth: 0, into: &found)

            var panels: [PanelRect] = []
            for box in found {
                let w = box.x1 - box.x0, h = box.y1 - box.y0
                if Double(w) < 0.06 * Double(width) || Double(h) < 0.06 * Double(height) { continue }
                if Double(w * h) < 0.025 * Double(width * height) { continue }
                if scan.inkFraction(of: box) < 0.02 { continue }            // blank strip: margin, credits
                panels.append(PanelRect(x: Double(box.x0) / Double(width), y: Double(box.y0) / Double(height),
                                        width: Double(w) / Double(width), height: Double(h) / Double(height)))
            }
            if (2...14).contains(panels.count) { return panels }
        }
        return []
    }

    // MARK: - Implementation

    private struct Box {
        var x0: Int, y0: Int, x1: Int, y1: Int
    }

    private struct Scan {
        let luma: [UInt8]
        let ink: [Bool]
        let width: Int
        let height: Int
        let rightToLeft: Bool

        func inkFraction(of box: Box) -> Double {
            var count = 0
            for y in box.y0..<box.y1 {
                let row = y * width
                for x in box.x0..<box.x1 where ink[row + x] { count += 1 }
            }
            let area = (box.x1 - box.x0) * (box.y1 - box.y0)
            return area > 0 ? Double(count) / Double(area) : 0
        }

        /// Ink count of every row (`horizontal`) or column of the box.
        private func profile(_ box: Box, rows: Bool) -> [Int] {
            if rows {
                return (box.y0..<box.y1).map { y in
                    var count = 0
                    let base = y * width
                    for x in box.x0..<box.x1 where ink[base + x] { count += 1 }
                    return count
                }
            }
            var counts = [Int](repeating: 0, count: box.x1 - box.x0)
            for y in box.y0..<box.y1 {
                let base = y * width
                for x in box.x0..<box.x1 where ink[base + x] { counts[x - box.x0] += 1 }
            }
            return counts
        }

        /// The box shrunk to where there is ink: the page margins fall away.
        private func trimmed(_ box: Box) -> Box? {
            let rows = profile(box, rows: true), cols = profile(box, rows: false)
            let rowLimit = strictTolerance * Double(box.x1 - box.x0)
            let colLimit = strictTolerance * Double(box.y1 - box.y0)
            guard let firstRow = rows.firstIndex(where: { Double($0) > rowLimit }),
                  let lastRow = rows.lastIndex(where: { Double($0) > rowLimit }),
                  let firstCol = cols.firstIndex(where: { Double($0) > colLimit }),
                  let lastCol = cols.lastIndex(where: { Double($0) > colLimit }) else { return nil }
            return Box(x0: box.x0 + firstCol, y0: box.y0 + firstRow, x1: box.x0 + lastCol + 1, y1: box.y0 + lastRow + 1)
        }

        /// Maximal stretches of `true` that are at least `minLength` long, as (start, endExclusive).
        private func runs(of flags: [Bool], minLength: Int) -> [(Int, Int)] {
            var result: [(Int, Int)] = []
            var start: Int?
            for (i, flag) in flags.enumerated() {
                if flag, start == nil { start = i }
                if !flag, let s = start {
                    if i - s >= minLength { result.append((s, i)) }
                    start = nil
                }
            }
            if let s = start, flags.count - s >= minLength { result.append((s, flags.count)) }
            return result
        }

        /// The pieces between gutters. A gutter that would leave a sliver thinner than `minPiece` (a panel's
        /// own border line, say) is dropped, which merges the pieces on either side.
        private func pieces(between gutters: [(Int, Int)], length: Int, minPiece: Int) -> [(Int, Int)] {
            var gutters = gutters
            while true {
                var edges = [0]
                for (a, b) in gutters { edges.append(a); edges.append(b) }
                edges.append(length)
                var pieces: [(Int, Int)] = []
                var i = 0
                while i < edges.count { pieces.append((edges[i], edges[i + 1])); i += 2 }
                guard let thin = pieces.firstIndex(where: { $0.1 - $0.0 < minPiece }), !gutters.isEmpty else { return pieces }
                gutters.remove(at: thin < gutters.count ? thin : gutters.count - 1)
            }
        }

        private func isDark(_ line: [UInt8]?) -> Bool {
            guard let line, !line.isEmpty else { return false }
            return Double(line.filter { $0 < 150 }.count) / Double(line.count) >= 0.5
        }

        private func line(rowOrColumn index: Int, rows: Bool, box: Box) -> [UInt8] {
            if rows { return (box.x0..<box.x1).map { luma[index * width + $0] } }
            return (box.y0..<box.y1).map { luma[$0 * width + index] }
        }

        /// Cuts the box along its empty lines in one direction. Offsets are relative to the box's start.
        private func split(_ box: Box, horizontal: Bool, tolerance: Double) -> [(Int, Int)]? {
            let counts = profile(box, rows: horizontal)
            let across = horizontal ? box.x1 - box.x0 : box.y1 - box.y0
            let origin = horizontal ? box.y0 : box.x0
            let minGutter = max(2, Int((0.003 * Double(max(width, height))).rounded()))
            let minPiece = max(4, Int(0.025 * Double(horizontal ? height : width)))
            let empty = counts.map { Double($0) <= tolerance * Double(across) }
            var gutters = runs(of: empty, minLength: minGutter)

            if tolerance > strictTolerance {
                // A looser gutter only counts with a dark panel border running along both sides of it,
                // so a bright sky inside a panel is not mistaken for one.
                gutters = gutters.filter { a, b in
                    let before = [1, 2].map { k -> [UInt8]? in
                        a - k >= 0 ? line(rowOrColumn: origin + a - k, rows: horizontal, box: box) : nil
                    }
                    let after = [1, 2].map { k -> [UInt8]? in
                        b + k - 1 < counts.count ? line(rowOrColumn: origin + b + k - 1, rows: horizontal, box: box) : nil
                    }
                    return before.contains(where: isDark) && after.contains(where: isDark)
                }
            }
            let result = pieces(between: gutters, length: counts.count, minPiece: minPiece)
            return result.count > 1 ? result : nil
        }

        func cut(_ region: Box, depth: Int, into found: inout [Box]) {
            guard let box = trimmed(region) else { return }
            if depth < 8 {
                for tolerance in [strictTolerance, looseTolerance] {
                    if let parts = split(box, horizontal: true, tolerance: tolerance) {
                        for (a, b) in parts {
                            cut(Box(x0: box.x0, y0: box.y0 + a, x1: box.x1, y1: box.y0 + b), depth: depth + 1, into: &found)
                        }
                        return
                    }
                    if var parts = split(box, horizontal: false, tolerance: tolerance) {
                        if rightToLeft { parts.reverse() }
                        for (a, b) in parts {
                            cut(Box(x0: box.x0 + a, y0: box.y0, x1: box.x0 + b, y1: box.y1), depth: depth + 1, into: &found)
                        }
                        return
                    }
                }
            }
            found.append(box)
        }
    }
}
