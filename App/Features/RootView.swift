import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var app = app
        ZStack(alignment: .bottom) {
            AppBackground()
            Group {
                switch app.tab {
                case .home: HomeView()
                case .manga: BrowseView(kind: .manga)
                case .comics: BrowseView(kind: .comic)
                case .library: LibraryView()
                case .stats: StatsView()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { VerificationBanner() }
            FloatingTabBar(selection: $app.tab)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
        }
        .sheet(isPresented: $app.showProfile) {
            ProfileSheet()
                .presentationDetents([.large])
                .presentationCornerRadius(44)
                .presentationBackground(Theme.bgBase)
        }
        .verificationSheet($app.verifyRequest)
        .alert("Couldn't open verification", isPresented: Binding(
            get: { app.verifyError != nil }, set: { if !$0 { app.verifyError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(app.verifyError ?? "") }
        .alert("Add repository?", isPresented: Binding(
            get: { app.pendingRepoURL != nil },
            set: { if !$0 { app.pendingRepoURL = nil } })) {
            Button("Add") {
                if let url = app.pendingRepoURL {
                    Task {
                        try? await app.db.addRepo(url: url.absoluteString, name: url.host ?? url.absoluteString)
                        await refreshSourceCount()
                    }
                }
                app.pendingRepoURL = nil
            }
            Button("Cancel", role: .cancel) { app.pendingRepoURL = nil }
        } message: {
            Text("\(app.pendingRepoURL?.absoluteString ?? "")\n\nExtensions from a repository run code inside this app. Only add repositories you trust. Nothing is installed or enabled automatically.")
        }
        .task {
            await refreshSourceCount()
            await app.repos.pruneOrphans()
            await app.runtime.prepare()
            app.runtimeEpoch += 1
            await app.configureDownloads()
            await app.downloads.start()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { app.enteredBackground() }
        }
        .onChange(of: app.showProfile) { _, open in
            if !open { Task { await refreshSourceCount() } }
        }
    }

    private func refreshSourceCount() async {
        app.installedSourceCount = (try? await app.db.installedSources().count) ?? 0
    }
}
