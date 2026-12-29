import Foundation
import ReaderCore

/// Remembers, per chapter, where Smart Panel was (page, panel, reading direction) and any boxes the person
/// set by hand. Kept in UserDefaults as one small JSON blob; the most recently used chapters are kept.
final class SmartPanelStore: @unchecked Sendable {
    static let shared = SmartPanelStore()

    private struct Record: Codable {
        var position: SmartPosition?
        var overrides: [Int: [PanelRect]] = [:]
        var touched: Date
    }

    private static let defaultsKey = "smartpanel.records.v1"
    private static let limit = 200

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var records: [String: Record]
    private var saveScheduled = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = decoded
        } else {
            records = [:]
        }
    }

    // MARK: Position

    func position(for key: String) -> SmartPosition? {
        lock.lock(); defer { lock.unlock() }
        return records[key]?.position
    }

    func save(_ position: SmartPosition, for key: String) {
        lock.lock()
        var record = records[key] ?? Record(position: nil, touched: Date())
        record.position = position
        record.touched = Date()
        records[key] = record
        lock.unlock()
        scheduleSave()
    }

    // MARK: Hand-set boxes

    func overrides(for key: String) -> [Int: [PanelRect]] {
        lock.lock(); defer { lock.unlock() }
        return records[key]?.overrides ?? [:]
    }

    /// `nil` puts the page back to automatic detection.
    func setOverride(_ panels: [PanelRect]?, page: Int, for key: String) {
        lock.lock()
        var record = records[key] ?? Record(position: nil, touched: Date())
        if let panels, !panels.isEmpty { record.overrides[page] = panels } else { record.overrides[page] = nil }
        record.touched = Date()
        records[key] = record
        lock.unlock()
        scheduleSave()
    }

    // MARK: Writing

    /// Writes at once (leaving the reader, going to the background).
    func flush() {
        lock.lock()
        if records.count > Self.limit {
            let keep = records.sorted { $0.value.touched > $1.value.touched }.prefix(Self.limit)
            records = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        let snapshot = records
        saveScheduled = false
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    /// Taps come quickly; write once things go quiet.
    private func scheduleSave() {
        lock.lock()
        if saveScheduled { lock.unlock(); return }
        saveScheduled = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.flush() }
    }
}
