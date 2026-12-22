import SwiftUI

enum HomeLayout: String, CaseIterable {
    case rails, grid
}

/// How the For you page lays out its covers. Built from the saved preferences.
struct CatalogLayout: Equatable {
    var grid = false
    /// 0 = automatic (the classic card size).
    var columns = 0
    /// 0 = every item in a section.
    var limit = 0
    var showTitles = true
    var showRatings = true
    /// Width of the content area, measured by the screen. 0 until it is known.
    var width: CGFloat = 0

    static let rails = CatalogLayout()

    var gap: CGFloat { 12 }
    var compact: Bool { columns >= 3 }

    private var available: CGFloat { width > 0 ? width : UIScreen.main.bounds.width - 32 }

    /// Width of the cover inside a card, or nil for the classic fixed-size rail cards.
    var coverWidth: CGFloat? {
        if !grid && columns == 0 { return nil }
        let count = CGFloat(columns > 0 ? columns : 2)
        // In a rail the next card peeks in, so it shows a little under `columns` cards' worth of space.
        let outer = grid ? (available - gap * (count - 1)) / count : (available - gap * count) / (count + 0.3)
        let padding: CGFloat = compact ? 12 : 20
        return max(60, (outer - padding).rounded(.down))
    }
}

/// Measures the width of the view it is placed behind and reports it.
struct WidthProbe: View {
    @Binding var width: CGFloat
    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { width = geo.size.width }
                .onChange(of: geo.size.width) { _, new in width = new }
        }
    }
}

/// Customise the For you page. Every value is saved on the device and read by `HomeView`.
struct HomeSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("home.layout") private var layoutRaw = HomeLayout.rails.rawValue
    @AppStorage("home.columns") private var columns = 0
    @AppStorage("home.sectionLimit") private var limit = 0
    @AppStorage("home.showTitles") private var showTitles = true
    @AppStorage("home.showRatings") private var showRatings = true
    @AppStorage("home.continueCount") private var continueCount = 3
    @AppStorage("home.showSourceChips") private var showSourceChips = true
    @AppStorage("home.showGreeting") private var showGreeting = true

    private var layout: HomeLayout { HomeLayout(rawValue: layoutRaw) ?? .rails }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                SettingsCard("Layout",
                             footer: layout == .grid
                                ? "Covers sit side by side, section after section."
                                : "Each section scrolls sideways. The next cover peeks in so you can tell there is more.") {
                    PillSelector(items: [PillItem(id: HomeLayout.rails, title: "Rails", icon: "rectangle.grid.1x2"),
                                         PillItem(id: HomeLayout.grid, title: "Grid", icon: "square.grid.2x2")],
                                 selection: Binding(get: { layout }, set: { layoutRaw = $0.rawValue }))
                    ColumnsPreview(columns: columns == 0 ? 2 : columns, grid: layout == .grid)
                    labelled("Items per row") {
                        choices([(0, "Auto"), (2, "2"), (3, "3"), (4, "4")], selection: $columns)
                    }
                }
                SettingsCard("Cards") {
                    ToggleRow(title: "Show titles", isOn: $showTitles)
                    ToggleRow(title: "Show ratings", isOn: $showRatings)
                    labelled("Items per section") {
                        choices([(6, "6"), (9, "9"), (12, "12"), (0, "All")], selection: $limit)
                    }
                }
                SettingsCard("Page") {
                    labelled("Continue reading") {
                        choices([(0, "Off"), (1, "1"), (2, "2"), (3, "3")], selection: $continueCount)
                    }
                    ToggleRow(title: "Source chips", subtitle: "Switch between sources at the top", isOn: $showSourceChips)
                    ToggleRow(title: "Greeting line", subtitle: "The line under For you", isOn: $showGreeting)
                }
                Button("Reset For you settings", role: .destructive) { reset() }
                    .font(.app(16, .medium)).padding(.top, 4)
            }
            .padding(.horizontal, 16).padding(.bottom, 40)
        }
        .background(Theme.bgBase.ignoresSafeArea())
    }

    private var header: some View {
        ZStack {
            Text("For You Settings").font(.app(20, .semibold)).foregroundStyle(.white)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 52, height: 52).background(Color.black.opacity(0.55), in: Circle())
                        .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
                }
                .accessibilityLabel("Close")
                Spacer()
            }
        }
        .padding(.top, 14)
    }

    private func labelled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.app(15)).foregroundStyle(Theme.textSecondary)
            content()
        }
    }

    private func choices(_ options: [(Int, String)], selection: Binding<Int>) -> some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.0) { value, title in
                Button { selection.wrappedValue = value } label: {
                    Text(title).font(.app(16, .medium))
                        .foregroundStyle(selection.wrappedValue == value ? Theme.accentInk : .white.opacity(0.85))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selection.wrappedValue == value ? Theme.accent : Color.white.opacity(0.06), in: Capsule())
                }
            }
        }
    }

    private func reset() {
        layoutRaw = HomeLayout.rails.rawValue
        columns = 0; limit = 0
        showTitles = true; showRatings = true
        continueCount = 3; showSourceChips = true; showGreeting = true
    }
}

/// A small sketch of what the chosen layout looks like.
private struct ColumnsPreview: View {
    let columns: Int
    let grid: Bool

    var body: some View {
        // Rails show one extra card peeking in at the edge.
        let shown = grid ? columns : columns + 1
        HStack(spacing: 8) {
            ForEach(0..<shown, id: \.self) { index in
                RoundedRectangle(cornerRadius: columns >= 3 ? 8 : 12, style: .continuous)
                    .fill(Theme.accent.opacity(grid || index < columns ? 0.35 : 0.15))
                    .frame(width: 48, height: 68)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 68)
    }
}
