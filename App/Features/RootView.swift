import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var app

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
        .task { await refreshSourceCount() }
        .onChange(of: app.showProfile) { _, open in
            if !open { Task { await refreshSourceCount() } }
        }
    }

    private func refreshSourceCount() async {
        app.installedSourceCount = (try? await app.db.installedSources().count) ?? 0
    }
}
