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

/// Finds the panels of a comic or manga page and says how sure it is.
///
/// Two independent methods look at a small greyscale copy of the page:
/// - **Gutters**: strips of paper that run all the way across (or down) a region split it, again and again.
///   Exact for layouts that can be cut with straight lines.
/// - **Components**: the paper connected to the page edge (margins and gutters) is removed, and what is left
///   falls apart into one shape per panel. Handles pinwheel, staggered and diagonal layouts.
///
/// Each candidate is scored: how much of the art it covers, how much ink it leaves out, whether boxes overlap or
/// still contain a gutter (panels merged), and how clean the cuts were. When both methods agree, confidence
/// rises. Pages with two pages side by side are split at the fold and read page by page.
///
/// It needs no image library: hand it the page as 8-bit greyscale, downsized to roughly 600 to 800 pixels on
/// its longest side. Callers should use the panels only when `isReliable`, and otherwise fall back.
public enum PanelDetector {
    /// Share of a row or column that may be "ink" and still count as an empty gutter line.
    static let strictTolerance = 0.0025
    /// Used only when a strict pass finds nothing, and only for gutters bordered by dark panel edges.
    static let looseTolerance = 0.08

    /// The panels when the detector is sure of them, otherwise none.
    public static func detect(luma: [UInt8], width: Int, height: Int, rightToLeft: Bool) -> [PanelRect] {
        let result = analyse(luma: luma, width: width, height: height, rightToLeft: rightToLeft)
        return result.hasUsablePanels ? result.panels : []
    }

    /// - Parameters:
    ///   - luma: `width * height` bytes, row by row, 0 = black, 255 = white.
    ///   - rightToLeft: manga order: columns, and the pages of a spread, are visited right to left.
    public static func analyse(luma: [UInt8], width: Int, height: Int, rightToLeft: Bool) -> PanelAnalysis {
        guard width >= 32, height >= 32, luma.count >= width * height else {
            return PanelAnalysis(panels: [], confidence: 0.4, mode: .wholePage)
        }

        var layouts: [Layout] = []
        var wholes: [Double] = []

        let scans = paperCandidates(luma).enumerated().map {
            (index: $0.offset, scan: PageScan(luma: luma, ink: $0.element, width: width, height: height, rightToLeft: rightToLeft))
        }
        // The polarity whose paper touches the page edge is the real one: test it first.
        let ordered = scans.sorted { a, b in
            a.scan.borderPaper != b.scan.borderPaper ? a.scan.borderPaper > b.scan.borderPaper : a.index < b.index
        }
        for entry in ordered {
            let scan = entry.scan
            if scan.borderPaper < 0.05 && !wholes.isEmpty { continue }
            if scan.inkFraction(of: Box(x0: 0, y0: 0, x1: width, y1: height)) < 0.004 {
                return PanelAnalysis(panels: [], confidence: 1, mode: .blank)
            }
            guard let content = scan.content() else { continue }
            let background = scan.background()
            var found: [Layout] = []

            if let fold = scan.spreadFold() {
                var halves: [[Box]] = []
                for (from, to) in [(0, fold), (fold, width)] {
                    let half = scan.slice(from: from, to: to)
                    var boxes = half.panelsOfOnePage()
                    if boxes.isEmpty, let whole = half.content() { boxes = [whole] }       // a half with no layout is one piece
                    halves.append(boxes.map { Box(x0: $0.x0 + from, y0: $0.y0, x1: $0.x1 + from, y1: $0.y1) })
                }
                let boxes = (rightToLeft ? Array(halves.reversed()) : halves).flatMap { $0 }
                if !boxes.isEmpty {
                    found.append(Layout(mode: .spread, boxes: boxes,
                                        confidence: scan.score(boxes, content: content, quality: 0.95, background: background)))
                }
            }

            let cut = scan.guillotine()
            let gutterBoxes = cut.boxes.filter { scan.keeps($0) }
            if (2...14).contains(gutterBoxes.count) {
                found.append(Layout(mode: .gutters, boxes: gutterBoxes,
                                    confidence: scan.score(gutterBoxes, content: content, quality: cut.quality, background: background)))
            }

            if let shapes = scan.components(background: background) {
                let kept = shapes.filter { scan.keeps($0) }
                if (2...14).contains(kept.count) {
                    let inOrder = scan.ordered(kept)
                    found.append(Layout(mode: .components, boxes: inOrder,
                                        confidence: scan.score(inOrder, content: content, quality: 0.9, background: background)))
                }
            }

            // Two methods that agree on the same panels are more trustworthy than either alone.
            if let g = found.first(where: { $0.mode == .gutters }), let c = found.first(where: { $0.mode == .components }),
               g.boxes.count == c.boxes.count {
                let total = g.boxes.map { a in c.boxes.map { iou(a, $0) }.max() ?? 0 }.reduce(0, +)
                if total / Double(g.boxes.count) >= 0.85 {
                    for index in found.indices { found[index].confidence = min(1, found[index].confidence + 0.1) }
                }
            }
            layouts += found

            // No layout: a splash page, or a layout that could not be read. Gutter-like paper inside the art
            // says the latter.
            let interior = background.map { scan.fraction(of: $0, in: content) } ?? 0
            wholes.append(interior < 0.008 ? 0.9 : 0.4)
        }

        func answer(_ layout: Layout) -> PanelAnalysis {
            PanelAnalysis(panels: layout.boxes.map { $0.fractions(width: width, height: height) },
                          confidence: layout.confidence, mode: layout.mode)
        }
        let threshold = PanelAnalysis.reliableThreshold
        if let sure = bestLayout(layouts.filter { $0.confidence >= threshold }) { return answer(sure) }
        let topLayout = bestLayout(layouts)
        if let whole = wholes.first(where: { $0 >= threshold }), topLayout == nil || (topLayout?.confidence ?? 0) < 0.5 {
            return PanelAnalysis(panels: [], confidence: whole, mode: .wholePage)
        }
        let topWhole = wholes.max()
        if let layout = topLayout, topWhole == nil || layout.confidence >= (topWhole ?? 0) { return answer(layout) }
        return PanelAnalysis(panels: [], confidence: topWhole ?? 0.9, mode: .wholePage)
    }

    // MARK: - Implementation

    private struct Box: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
        var area: Int { max(0, width) * max(0, height) }

        func fractions(width pageWidth: Int, height pageHeight: Int) -> PanelRect {
            PanelRect(x: Double(x0) / Double(pageWidth), y: Double(y0) / Double(pageHeight),
                      width: Double(width) / Double(pageWidth), height: Double(height) / Double(pageHeight))
        }
    }

    private struct Layout {
        var mode: PanelMode
        var boxes: [Box]
        var confidence: Double
    }

    private static func bestLayout(_ layouts: [Layout]) -> Layout? {
        var best: Layout?
        for layout in layouts where best == nil || layout.confidence > (best?.confidence ?? 0) { best = layout }
        return best
    }

    private static func smoothstep(_ low: Double, _ high: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }

    /// Intersection over union of two boxes.
    private static func iou(_ a: Box, _ b: Box) -> Double {
        let ix = max(0, min(a.x1, b.x1) - max(a.x0, b.x0)), iy = max(0, min(a.y1, b.y1) - max(a.y0, b.y0))
        let inter = ix * iy
        let union = a.area + b.area - inter
        return union > 0 ? Double(inter) / Double(union) : 0
    }

    /// Which pixels are "ink" if the paper is light, and if it is dark. The paper level is the most common
    /// bright (or dark) value, so yellowed and tinted scans still work.
    private static func paperCandidates(_ luma: [UInt8]) -> [[Bool]] {
        var histogram = [Int](repeating: 0, count: 256)
        for value in luma { histogram[Int(value)] += 1 }
        func peak(_ range: Range<Int>) -> Int? {
            var best: Int?
            for i in range where histogram[i] > 0 && (best == nil || histogram[i] > histogram[best ?? 0]) { best = i }
            return best
        }
        var result: [[Bool]] = []
        if let level = peak(128..<256) {
            let limit = max(150, level - 40)
            result.append(luma.map { Int($0) < limit })
        }
        if let level = peak(0..<128) {
            let limit = min(110, level + 40)
            result.append(luma.map { Int($0) > limit })
        }
        return result
    }

    // MARK: Morphology and labelling

    /// Square-window erosion (every pixel in the window set) or dilation (any pixel set). Pixels outside the
    /// image count as unset.
    private static func morph(_ mask: [Bool], width: Int, height: Int, radius r: Int, erode: Bool) -> [Bool] {
        func run(_ source: [Bool], lines: Int, length: Int, index: (Int, Int) -> Int) -> [Bool] {
            var out = [Bool](repeating: false, count: source.count)
            var prefix = [Int](repeating: 0, count: length + 1)
            for line in 0..<lines {
                for i in 0..<length { prefix[i + 1] = prefix[i] + (source[index(line, i)] ? 1 : 0) }
                for i in 0..<length {
                    let low = i - r, high = i + r
                    if erode {
                        out[index(line, i)] = low >= 0 && high < length && prefix[high + 1] - prefix[low] == 2 * r + 1
                    } else {
                        out[index(line, i)] = prefix[min(high, length - 1) + 1] - prefix[max(low, 0)] > 0
                    }
                }
            }
            return out
        }
        let across = run(mask, lines: height, length: width) { $0 * width + $1 }
        return run(across, lines: width, length: height) { $1 * width + $0 }
    }

    private struct Component {
        var minX: Int, minY: Int, maxX: Int, maxY: Int
        var count: Int
    }

    private static func connectedComponents(_ mask: [Bool], width: Int, height: Int, eight: Bool) -> [Component] {
        var seen = [Bool](repeating: false, count: mask.count)
        var stack: [Int] = []
        var result: [Component] = []
        for start in 0..<mask.count where mask[start] && !seen[start] {
            seen[start] = true
            stack.append(start)
            var component = Component(minX: width, minY: height, maxX: -1, maxY: -1, count: 0)
            while let p = stack.popLast() {
                let x = p % width, y = p / width
                component.count += 1
                component.minX = min(component.minX, x); component.maxX = max(component.maxX, x)
                component.minY = min(component.minY, y); component.maxY = max(component.maxY, y)
                for dy in -1...1 {
                    for dx in -1...1 {
                        if dx == 0 && dy == 0 { continue }
                        if !eight && dx != 0 && dy != 0 { continue }
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                        let q = ny * width + nx
                        if mask[q] && !seen[q] { seen[q] = true; stack.append(q) }
                    }
                }
            }
            result.append(component)
        }
        return result
    }

    private static func mergeOverlapping(_ input: [Box]) -> [Box] {
        var boxes = input
        var changed = true
        while changed {
            changed = false
            search: for i in boxes.indices {
                for j in boxes.indices where j > i {
                    let a = boxes[i], b = boxes[j]
                    let ix = max(0, min(a.x1, b.x1) - max(a.x0, b.x0)), iy = max(0, min(a.y1, b.y1) - max(a.y0, b.y0))
                    let small = min(a.area, b.area)
                    if small > 0, Double(ix * iy) / Double(small) > 0.35 {
                        boxes[i] = Box(x0: min(a.x0, b.x0), y0: min(a.y0, b.y0), x1: max(a.x1, b.x1), y1: max(a.y1, b.y1))
                        boxes.remove(at: j)
                        changed = true
                        break search
                    }
                }
            }
        }
        return boxes
    }

    // MARK: The page

    private struct PageScan {
        let luma: [UInt8]
        let ink: [Bool]
        let width: Int
        let height: Int
        let rightToLeft: Bool

        /// Share of the page edge that is paper: near 1 for a page with margins, near 0 for art that bleeds.
        var borderPaper: Double {
            var paper = 0
            for x in 0..<width {
                if !ink[x] { paper += 1 }
                if !ink[(height - 1) * width + x] { paper += 1 }
            }
            for y in 0..<height {
                if !ink[y * width] { paper += 1 }
                if !ink[y * width + width - 1] { paper += 1 }
            }
            return Double(paper) / Double(2 * (width + height))
        }

        func inkFraction(of box: Box) -> Double {
            guard box.area > 0 else { return 0 }
            var count = 0
            for y in box.y0..<box.y1 {
                let row = y * width
                for x in box.x0..<box.x1 where ink[row + x] { count += 1 }
            }
            return Double(count) / Double(box.area)
        }

        func fraction(of mask: [Bool], in box: Box) -> Double {
            guard box.area > 0 else { return 0 }
            var count = 0
            for y in box.y0..<box.y1 {
                let row = y * width
                for x in box.x0..<box.x1 where mask[row + x] { count += 1 }
            }
            return Double(count) / Double(box.area)
        }

        /// Big and inky enough to be a panel (not a margin, a caption strip or a speck).
        func keeps(_ box: Box) -> Bool {
            if Double(box.width) < 0.06 * Double(width) || Double(box.height) < 0.06 * Double(height) { return false }
            if Double(box.area) < 0.025 * Double(width * height) { return false }
            return inkFraction(of: box) >= 0.02
        }

        func content() -> Box? { trimmed(Box(x0: 0, y0: 0, x1: width, y1: height)) }

        func slice(from: Int, to: Int) -> PageScan {
            var l: [UInt8] = [], k: [Bool] = []
            l.reserveCapacity((to - from) * height); k.reserveCapacity((to - from) * height)
            for y in 0..<height {
                let base = y * width
                l.append(contentsOf: luma[(base + from)..<(base + to)])
                k.append(contentsOf: ink[(base + from)..<(base + to)])
            }
            return PageScan(luma: l, ink: k, width: to - from, height: height, rightToLeft: rightToLeft)
        }

        // MARK: Gutter cutting

        /// Ink count of every row (`rows`) or column of the box.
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
        func trimmed(_ box: Box) -> Box? {
            guard box.width > 0, box.height > 0 else { return nil }
            let rows = profile(box, rows: true), cols = profile(box, rows: false)
            let rowLimit = PanelDetector.strictTolerance * Double(box.width)
            let colLimit = PanelDetector.strictTolerance * Double(box.height)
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

        /// The pieces between gutters. A gutter that would leave a sliver thinner than `minPiece` (a panel's own
        /// border line, say) is dropped, which merges the pieces on either side.
        private func pieces(between gutters: [(Int, Int)], length: Int, minPiece: Int) -> [(Int, Int)] {
            var gutters = gutters
            while true {
                var edges = [0]
                for (a, b) in gutters { edges.append(a); edges.append(b) }
                edges.append(length)
                var parts: [(Int, Int)] = []
                var i = 0
                while i < edges.count { parts.append((edges[i], edges[i + 1])); i += 2 }
                guard let thin = parts.firstIndex(where: { $0.1 - $0.0 < minPiece }), !gutters.isEmpty else { return parts }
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
            let across = horizontal ? box.width : box.height
            let origin = horizontal ? box.y0 : box.x0
            let minGutter = max(2, Int((0.003 * Double(max(width, height))).rounded()))
            let minPiece = max(4, Int(0.025 * Double(horizontal ? height : width)))
            let empty = counts.map { Double($0) <= tolerance * Double(across) }
            var gutters = runs(of: empty, minLength: minGutter)

            if tolerance > PanelDetector.strictTolerance {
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

        private func cut(_ region: Box, depth: Int, found: inout [Box], qualities: inout [Double]) {
            guard let box = trimmed(region) else { return }
            if depth < 8 {
                for tolerance in [PanelDetector.strictTolerance, PanelDetector.looseTolerance] {
                    let quality = tolerance == PanelDetector.strictTolerance ? 1.0 : 0.7
                    if let parts = split(box, horizontal: true, tolerance: tolerance) {
                        qualities.append(quality)
                        for (a, b) in parts {
                            cut(Box(x0: box.x0, y0: box.y0 + a, x1: box.x1, y1: box.y0 + b), depth: depth + 1,
                                found: &found, qualities: &qualities)
                        }
                        return
                    }
                    if var parts = split(box, horizontal: false, tolerance: tolerance) {
                        qualities.append(quality)
                        if rightToLeft { parts.reverse() }
                        for (a, b) in parts {
                            cut(Box(x0: box.x0 + a, y0: box.y0, x1: box.x0 + b, y1: box.y1), depth: depth + 1,
                                found: &found, qualities: &qualities)
                        }
                        return
                    }
                }
            }
            found.append(box)
        }

        /// Boxes from cutting along gutters, and how clean the cuts were (1 = every cut was a clear gutter).
        func guillotine() -> (boxes: [Box], quality: Double) {
            var found: [Box] = []
            var qualities: [Double] = []
            cut(Box(x0: 0, y0: 0, x1: width, y1: height), depth: 0, found: &found, qualities: &qualities)
            let quality = qualities.isEmpty ? 1 : qualities.reduce(0, +) / Double(qualities.count)
            return (found, quality)
        }

        // MARK: Shapes

        /// Paper connected to the page edge: margins and gutters. Nil when the art bleeds off every edge.
        func background() -> [Bool]? {
            guard borderPaper >= 0.05 else { return nil }
            var bg = [Bool](repeating: false, count: ink.count)
            var stack: [Int] = []
            func seed(_ x: Int, _ y: Int) {
                let i = y * width + x
                if !ink[i] && !bg[i] { bg[i] = true; stack.append(i) }
            }
            for x in 0..<width { seed(x, 0); seed(x, height - 1) }
            for y in 0..<height { seed(0, y); seed(width - 1, y) }
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                if x > 0 { seed(x - 1, y) }
                if x < width - 1 { seed(x + 1, y) }
                if y > 0 { seed(x, y - 1) }
                if y < height - 1 { seed(x, y + 1) }
            }
            return bg
        }

        /// One box per separate shape once the margins and gutters are taken away.
        func components(background: [Bool]?) -> [Box]? {
            guard let background else { return nil }
            let mask = background.map { !$0 }
            let r = max(1, Int((0.003 * Double(max(width, height))).rounded()))
            // Opening removes bridges thinner than the window, such as a balloon tail crossing a gutter.
            let opened = PanelDetector.morph(PanelDetector.morph(mask, width: width, height: height, radius: r, erode: true),
                                             width: width, height: height, radius: r, erode: false)
            var boxes: [Box] = []
            for c in PanelDetector.connectedComponents(opened, width: width, height: height, eight: true)
            where Double(c.count) >= 0.01 * Double(width * height) {
                boxes.append(Box(x0: max(0, c.minX - r), y0: max(0, c.minY - r),
                                 x1: min(width, c.maxX + 1 + r), y1: min(height, c.maxY + 1 + r)))
            }
            return PanelDetector.mergeOverlapping(boxes)
        }

        func ordered(_ boxes: [Box]) -> [Box] {
            let order = PanelOrdering.orderIndices(
                of: boxes.map { (x0: Double($0.x0), y0: Double($0.y0), x1: Double($0.x1), y1: Double($0.y1)) },
                rightToLeft: rightToLeft)
            return order.map { boxes[$0] }
        }

        /// One page of a spread, or a single page: panels by gutters, else by shapes, else none.
        func panelsOfOnePage() -> [Box] {
            let cut = guillotine().boxes.filter { keeps($0) }
            if cut.count >= 2 { return cut }
            if let shapes = components(background: background()) {
                let kept = shapes.filter { keeps($0) }
                if kept.count >= 2 { return ordered(kept) }
            }
            return []
        }

        /// The column of the fold when the page is two pages side by side, else nil.
        func spreadFold() -> Int? {
            guard Double(width) / Double(height) >= 1.25 else { return nil }
            let low = Int(0.38 * Double(width)), high = Int(0.62 * Double(width))
            guard high > low else { return nil }
            var empty: [Bool] = []
            for x in low..<high {
                var count = 0
                for y in 0..<height where ink[y * width + x] { count += 1 }
                empty.append(Double(count) <= 0.08 * Double(height))
            }
            let found = runs(of: empty, minLength: 2)
            let centre = Double(width) / 2
            guard let nearest = found.min(by: {
                abs(Double(low) + Double($0.0 + $0.1) / 2 - centre) < abs(Double(low) + Double($1.0 + $1.1) / 2 - centre)
            }) else { return nil }
            return low + (nearest.0 + nearest.1) / 2
        }

        // MARK: Scoring

        /// Share of the boxes taken up by gutter-like paper (thin, connected to the page edge): panels merged
        /// together. Fat blobs of paper such as balloons are ignored.
        private func thinLeak(_ boxes: [Box], background: [Bool]?) -> Double {
            guard let background else { return 0 }
            let longest = Double(max(width, height))
            let inset = max(3, Int((0.005 * longest).rounded()))
            var mask = [Bool](repeating: false, count: ink.count)
            var maskCount = 0
            for b in boxes where b.width > 2 * inset && b.height > 2 * inset {
                for y in (b.y0 + inset)..<(b.y1 - inset) {
                    for x in (b.x0 + inset)..<(b.x1 - inset) where !mask[y * width + x] {
                        mask[y * width + x] = true
                        maskCount += 1
                    }
                }
            }
            var inside = [Bool](repeating: false, count: ink.count)
            var any = false
            for i in 0..<ink.count where mask[i] && background[i] { inside[i] = true; any = true }
            guard any else { return 0 }
            let radius = max(3, Int((0.012 * longest).rounded()))
            let fat = PanelDetector.morph(PanelDetector.morph(inside, width: width, height: height, radius: radius, erode: true),
                                          width: width, height: height, radius: radius, erode: false)
            var thin = [Bool](repeating: false, count: ink.count)
            for i in 0..<ink.count where inside[i] && !fat[i] { thin[i] = true }
            var kept = 0
            for c in PanelDetector.connectedComponents(thin, width: width, height: height, eight: true)
            where Double(max(c.maxY - c.minY + 1, c.maxX - c.minX + 1)) >= 0.2 * longest {
                kept += c.count
            }
            return Double(kept) / Double(max(1, maskCount))
        }

        /// 0...1: how much to trust `boxes` as the panels of this page.
        func score(_ boxes: [Box], content: Box, quality: Double, background: [Bool]?) -> Double {
            var mask = [Bool](repeating: false, count: ink.count)
            var total = 0
            for b in boxes {
                for y in max(0, b.y0)..<min(height, b.y1) {
                    for x in max(0, b.x0)..<min(width, b.x1) { mask[y * width + x] = true }
                }
                total += b.area
            }
            var union = 0, inkTotal = 0, inkOutside = 0
            for i in 0..<ink.count {
                if mask[i] { union += 1 }
                if ink[i] {
                    inkTotal += 1
                    if !mask[i] { inkOutside += 1 }
                }
            }
            let contentArea = Double(max(1, content.area))
            let coverage = Double(union) / contentArea
            let overlap = Double(total - union) / Double(max(1, total))
            let dropped = Double(inkOutside) / Double(max(1, inkTotal))
            let leak = thinLeak(boxes, background: background)
            let biggest = (boxes.map { Double($0.area) }.max() ?? 0) / contentArea
            let sizeFactor = (boxes.count >= 2 && biggest > 0.8) ? 0.6 : 1.0
            let value = (PanelDetector.smoothstep(0.5, 0.78, coverage)).squareRoot()
                * (1 - min(1, dropped / 0.12)) * (1 - min(1, overlap * 2)) * (1 - min(1, leak / 0.015))
                * quality * sizeFactor
            return min(1, max(0, value))
        }
    }
}
