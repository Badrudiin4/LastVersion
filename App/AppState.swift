import SwiftUI
import Observation
import ReaderCore
import ReaderPersistence

enum AppTab: String, CaseIterable, Identifiable {
    case home, manga, comics, library, stats
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .manga: return "Manga"
        case .comics: return "Comics"
        case .library: return "Library"
        case .stats: return "Stats"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .manga: return "book.closed"
        case .comics: return "text.bubble"
        case .library: return "books.vertical"
        case .stats: return "chart.bar.fill"
        }
    }
}

extension SourceKind {
    var displayName: String { self == .manga ? "Manga" : "Comics" }
}

@Observable
final class AppState {
    var tab: AppTab = .home
    var showProfile = false
    /// Incognito pauses history, reading time and progress. The reader must check this before every write.
    var incognito: Bool {
        didSet { UserDefaults.standard.set(incognito, forKey: "incognito") }
    }
    var installedSourceCount = 0
    /// Set by a `reader://add-repo?url=https://...` link. Never acted on without the user's confirmation.
    var pendingRepoURL: URL?
    let readerSettings = ReaderSettingsStore()

    let db: AppDatabase
    let gateway: SourceGateway

    init(db: AppDatabase, gateway: SourceGateway) {
        self.db = db
        self.gateway = gateway
        self.incognito = UserDefaults.standard.bool(forKey: "incognito")
    }
}

func greeting() -> String {
    switch Calendar.current.component(.hour, from: .now) {
    case 5..<12: return "Rise and shine"
    case 12..<17: return "Good afternoon"
    case 17..<22: return "Good evening"
    default: return "Burning the midnight oil?"
    }
}

extension AppState {
    /// Supported: reader://add-repo?url=<https URL>. Anything else is ignored.
    func handle(url: URL) {
        guard url.scheme == "reader", url.host == "add-repo",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value,
              let repo = URL(string: raw), repo.scheme == "https", repo.host != nil else { return }
        pendingRepoURL = repo
    }
}
