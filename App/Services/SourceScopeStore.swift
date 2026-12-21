import Foundation
import Observation
import ReaderCore
import ReaderPersistence

/// Which sources feed the "For you" page and global search, and which single source (if any) a section is
/// currently focused on. Persisted in UserDefaults.
@Observable
final class SourceScopeStore {
    private(set) var version = 0
    private var browseOff: Set<String>
    private var searchOff: Set<String>
    private var picked: [String: String]

    init() {
        let d = UserDefaults.standard
        browseOff = Set(d.stringArray(forKey: "scope.browseOff") ?? [])
        searchOff = Set(d.stringArray(forKey: "scope.searchOff") ?? [])
        picked = (d.dictionary(forKey: "scope.picked") as? [String: String]) ?? [:]
    }

    func inBrowse(_ id: String) -> Bool { !browseOff.contains(id) }
    func inSearch(_ id: String) -> Bool { !searchOff.contains(id) }

    func setBrowse(_ id: String, _ on: Bool) {
        if on { browseOff.remove(id) } else { browseOff.insert(id) }
        save()
    }

    func setSearch(_ id: String, _ on: Bool) {
        if on { searchOff.remove(id) } else { searchOff.insert(id) }
        save()
    }

    /// nil = "For you" (every source that is switched on for it).
    func selected(_ kind: SourceKind) -> String? { picked[kind.rawValue] }

    func select(_ id: String?, for kind: SourceKind) {
        picked[kind.rawValue] = id
        save()
    }

    func browseIds(kind: SourceKind, sources: [InstalledSource]) -> Set<String> {
        if let one = selected(kind), sources.contains(where: { $0.id == one }) { return [one] }
        return Set(sources.filter { inBrowse($0.id) }.map(\.id))
    }

    func searchIds(selected: String?, sources: [InstalledSource]) -> Set<String> {
        if let one = selected, sources.contains(where: { $0.id == one }) { return [one] }
        return Set(sources.filter { inSearch($0.id) }.map(\.id))
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(Array(browseOff), forKey: "scope.browseOff")
        d.set(Array(searchOff), forKey: "scope.searchOff")
        d.set(picked, forKey: "scope.picked")
        version += 1
    }
}
