import Foundation
import SwiftSoup

/// Handle table behind `host.parseHTML`. The script only ever sees integer handles; all parsing
/// happens here in Swift. Cleared after every script call.
final class HTMLArena {
    private var nodes: [Int: Element] = [:]
    private var next = 1
    private let limit = 200_000

    func parse(_ html: String) -> Int {
        guard let doc = try? SwiftSoup.parse(html) else { return 0 }
        return store(doc)
    }

    func select(_ id: Int, _ css: String) -> [Int] {
        guard let element = nodes[id], let found = try? element.select(css) else { return [] }
        var ids: [Int] = []
        for e in found.array() {
            guard nodes.count < limit else { break }
            ids.append(store(e))
        }
        return ids
    }

    func outer(_ id: Int) -> String { (try? nodes[id]?.outerHtml()) ?? "" }

    func parent(_ id: Int) -> Int {
        guard let p = nodes[id]?.parent() else { return 0 }
        return store(p)
    }

    func children(_ id: Int) -> [Int] {
        guard let element = nodes[id] else { return [] }
        return element.children().array().map { store($0) }
    }

    func text(_ id: Int) -> String { (try? nodes[id]?.text()) ?? "" }
    func html(_ id: Int) -> String { (try? nodes[id]?.html()) ?? "" }

    func attr(_ id: Int, _ name: String) -> String? {
        guard let element = nodes[id], element.hasAttr(name) else { return nil }
        return try? element.attr(name)
    }

    func reset() { nodes = [:]; next = 1 }

    private func store(_ element: Element) -> Int {
        let id = next
        next += 1
        nodes[id] = element
        return id
    }
}
