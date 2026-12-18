import SwiftUI
import ReaderPersistence
import ReaderRuntime

@main
struct ReaderApp: App {
    @State private var state: AppState

    init() {
        let support = URL.applicationSupportDirectory
        do {
            let db = try AppDatabase.open(directory: support.appending(path: "Database", directoryHint: .isDirectory))
            let files = ExtensionFiles(root: support.appending(path: "Extensions", directoryHint: .isDirectory))
            let http = URLSessionHTTPClient()
            let runtime = SourceRuntime(db: db, files: files, http: http)
            let repos = RepoService(db: db, files: files, http: http)
            let downloads = DownloadManager(db: db, runtime: runtime,
                                            root: support.appending(path: "Downloads", directoryHint: .isDirectory))
            _state = State(initialValue: AppState(db: db, runtime: runtime, repos: repos, downloads: downloads))
        } catch {
            fatalError("Could not open the library database: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(state)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onOpenURL { state.handle(url: $0) }
        }
    }
}
