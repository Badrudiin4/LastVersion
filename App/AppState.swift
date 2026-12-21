import SwiftUI
import UIKit
import Observation
import ReaderCore
import ReaderPersistence
import ReaderRuntime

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
    let downloadSettings = DownloadSettingsStore()
    let scope = SourceScopeStore()
    var downloadsPaused = false
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// Bumped whenever sources are (re)loaded so images that were blocked earlier get another chance.
    var runtimeEpoch = 0

    let db: AppDatabase
    let runtime: SourceRuntime
    let repos: RepoService
    let downloads: DownloadManager
    let gateway: SourceGateway

    init(db: AppDatabase, runtime: SourceRuntime, repos: RepoService, downloads: DownloadManager) {
        self.db = db
        self.runtime = runtime
        self.repos = repos
        self.downloads = downloads
        self.gateway = RuntimeGateway(runtime: runtime, downloads: downloads)
        self.incognito = UserDefaults.standard.bool(forKey: "incognito")
        self.downloadSettings.onChange = { settings in Task { await downloads.apply(settings) } }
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

extension AppState {
    /// Called once at launch, before the queue starts.
    func configureDownloads() async {
        await downloads.apply(downloadSettings.settings)
        downloadsPaused = await downloads.isPaused()
        await downloads.setIdleHandler { [weak self] completed, notify in
            Task { @MainActor in self?.downloadsWentIdle(completed: completed, notify: notify) }
        }
    }

    func setDownloadsPaused(_ paused: Bool) {
        downloadsPaused = paused
        Task { await downloads.setPaused(paused) }
    }

    /// Asks iOS for extra time to keep downloading after the app is backgrounded.
    func enteredBackground() {
        Task {
            guard await downloads.hasWork(), backgroundTask == .invalid else { return }
            backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func downloadsWentIdle(completed: Int, notify: Bool) {
        endBackgroundTask()
        if notify { DownloadNotifier.post(count: completed) }
    }
}
