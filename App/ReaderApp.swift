import SwiftUI
import ReaderPersistence

@main
struct ReaderApp: App {
    @State private var state: AppState

    init() {
        let dir = URL.applicationSupportDirectory.appending(path: "Database", directoryHint: .isDirectory)
        do {
            let db = try AppDatabase.open(directory: dir)
            _state = State(initialValue: AppState(db: db, gateway: UnavailableGateway()))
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
