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

    /// Sources whose site is currently showing a browser check, and the page that was blocked.
    var challengedSources: [SourceID: URL] = [:]
    /// Bumped whenever a verified site is recorded or forgotten, so badges and status rows refresh.
    var verificationVersion = 0
    /// Bumped when the person finishes verifying a source, so screens that failed can try again.
    var verifyEpoch = 0
    /// Drives the verification sheet shown from the root view.
    var verifyRequest: VerifyRequest?
    var verifyError: String?
    @ObservationIgnored private var verificationObserver: NSObjectProtocol?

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
        self.challengedSources = VerificationStore.shared.pendingChallenges()
        self.verificationObserver = NotificationCenter.default.addObserver(
            forName: VerificationStore.didChange, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.challengedSources = VerificationStore.shared.pendingChallenges()
            self.verificationVersion += 1
        }
    }
}

// MARK: Verification ("Verify access" for sites that show a browser check)

extension AppState {
    /// Works out where and as which browser to verify a source. Throws when the source names no website.
    func makeVerifyRequest(sourceId: SourceID) async throws -> VerifyRequest {
        guard let source = try await db.installedSources().first(where: { $0.id == sourceId }) else {
            throw SourceError.notEnabled
        }
        let target = try await runtime.verificationTarget(for: sourceId)
        return VerifyRequest(sourceId: sourceId, sourceName: source.manifest.name, target: target)
    }

    /// Opens the verification sheet from the root view (not for use inside another sheet or a full-screen cover).
    func beginVerification(sourceId: SourceID) {
        Task { @MainActor in
            do { verifyRequest = try await makeVerifyRequest(sourceId: sourceId) }
            catch { verifyError = error.localizedDescription }
        }
    }

    /// Called when a verification sheet closes. On success, screens that were showing an error load again.
    func verificationFinished(_ request: VerifyRequest, success: Bool) {
        guard success else { return }
        VerificationStore.shared.clearChallenge(sourceId: request.sourceId)
        verifyEpoch += 1
        runtimeEpoch += 1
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
