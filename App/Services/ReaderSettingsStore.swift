import Foundation
import Observation
import ReaderCore

/// Global reader defaults per library section, persisted as JSON in UserDefaults.
/// Per-series overrides live in the database (`readerPreference`).
@Observable
final class ReaderSettingsStore {
    private(set) var manga: ReaderSettings
    private(set) var comic: ReaderSettings

    init() {
        manga = Self.load("reader.settings.manga") ?? .defaults(for: .manga)
        comic = Self.load("reader.settings.comic") ?? .defaults(for: .comic)
    }

    func settings(for kind: SourceKind) -> ReaderSettings { kind == .manga ? manga : comic }

    func set(_ settings: ReaderSettings, for kind: SourceKind) {
        if kind == .manga { manga = settings } else { comic = settings }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: "reader.settings.\(kind.rawValue)")
        }
    }

    private static func load(_ key: String) -> ReaderSettings? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ReaderSettings.self, from: $0) }
    }
}
