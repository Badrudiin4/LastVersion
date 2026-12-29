import Foundation

/// Puts panels into reading order for left-to-right comics or right-to-left manga.
///
/// Layouts that can be cut with straight lines are read the way they were drawn: rows from the top, and the
/// columns inside a row from the reading side. Layouts that cannot (a tall panel beside two stacked ones is
/// fine, a pinwheel is not) fall back to grouping panels into rows by vertical overlap.
public enum PanelOrdering {
    public static func sorted(_ panels: [PanelRect], rightToLeft: Bool) -> [PanelRect] {
        let boxes = panels.enumerated().map { Item(tag: $0.offset, x0: $0.element.x, y0: $0.element.y,
                                                   x1: $0.element.x + $0.element.width, y1: $0.element.y + $0.element.height) }
        return order(boxes, rightToLeft: rightToLeft).map { panels[$0.tag] }
    }

    /// The same ordering for boxes in any units; returns indices into `boxes`.
    static func orderIndices(of boxes: [(x0: Double, y0: Double, x1: Double, y1: Double)], rightToLeft: Bool) -> [Int] {
        let items = boxes.enumerated().map { Item(tag: $0.offset, x0: $0.element.x0, y0: $0.element.y0, x1: $0.element.x1, y1: $0.element.y1) }
        return order(items, rightToLeft: rightToLeft).map(\.tag)
    }

    // MARK: -

    struct Item {
        var tag: Int
        var x0: Double, y0: Double, x1: Double, y1: Double
        var midX: Double { (x0 + x1) / 2 }
    }

    private static func order(_ boxes: [Item], rightToLeft: Bool) -> [Item] {
        guard boxes.count > 1 else { return boxes }
        let left = boxes.map(\.x0).min() ?? 0, right = boxes.map(\.x1).max() ?? 0
        let top = boxes.map(\.y0).min() ?? 0, bottom = boxes.map(\.y1).max() ?? 0
        let tolerance = 0.012 * max(right - left, bottom - top)

        // Rows first: if a straight horizontal line separates groups of panels, read the groups top to bottom.
        let rows = groups(boxes, start: { $0.y0 }, end: { $0.y1 }, tolerance: tolerance)
        if rows.count > 1 { return rows.flatMap { order($0, rightToLeft: rightToLeft) } }

        // Then columns, from the side the book is read from.
        var columns = groups(boxes, start: { $0.x0 }, end: { $0.x1 }, tolerance: tolerance)
        if columns.count > 1 {
            if rightToLeft { columns.reverse() }
            return columns.flatMap { order($0, rightToLeft: rightToLeft) }
        }
        return bands(boxes, rightToLeft: rightToLeft)
    }

    /// Panels grouped along one axis wherever a gap (beyond `tolerance` of overlap) separates them.
    private static func groups(_ boxes: [Item], start: (Item) -> Double, end: (Item) -> Double,
                               tolerance: Double) -> [[Item]] {
        let sorted = boxes.sorted { start($0) < start($1) }
        var result: [[Item]] = [[sorted[0]]]
        var reach = end(sorted[0])
        for box in sorted.dropFirst() {
            if start(box) >= reach - tolerance {
                result.append([box]); reach = end(box)
            } else {
                result[result.count - 1].append(box); reach = max(reach, end(box))
            }
        }
        return result
    }

    /// For layouts with no straight cut: a panel joins a row when it overlaps that row's first panel by at least
    /// half of the smaller height. Rows run top to bottom, panels within a row from the reading side.
    private static func bands(_ boxes: [Item], rightToLeft: Bool) -> [Item] {
        let sorted = boxes.sorted { ($0.y0, $0.x0) < ($1.y0, $1.x0) }
        var rows: [(anchor: Item, members: [Item])] = []
        for box in sorted {
            var placed = false
            for index in rows.indices {
                let anchor = rows[index].anchor
                let overlap = min(anchor.y1, box.y1) - max(anchor.y0, box.y0)
                if overlap >= 0.5 * min(anchor.y1 - anchor.y0, box.y1 - box.y0) {
                    rows[index].members.append(box); placed = true; break
                }
            }
            if !placed { rows.append((anchor: box, members: [box])) }
        }
        return rows.flatMap { row in
            row.members.sorted { rightToLeft ? $0.midX > $1.midX : $0.midX < $1.midX }
        }
    }
}
