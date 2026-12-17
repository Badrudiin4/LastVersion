import SwiftUI
import ReaderCore

extension PageLayout {
    var icon: String {
        switch self {
        case .single: return "rectangle.portrait"
        case .double: return "rectangle.split.2x1"
        case .continuous: return "arrow.up.and.down"
        }
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    let footer: String?
    let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.app(18, .medium)).foregroundStyle(Theme.accent)
            content
            if let footer {
                Text(footer).font(.app(13)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).glassCard(corner: 30)
    }
}

struct ToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.app(17))
                if let subtitle { Text(subtitle).font(.app(13)).foregroundStyle(Theme.textSecondary) }
            }
        }
        .tint(Theme.accent)
    }
}

/// Shared editor used for section defaults and for per-series overrides.
struct ReaderSettingsEditor: View {
    @Binding var settings: ReaderSettings

    var body: some View {
        VStack(spacing: 16) {
            SettingsCard("Preview", footer: "A live sketch of the page layout and the on-screen panels.") {
                ReaderPanelPreview(settings: settings)
                    .frame(height: 380).frame(maxWidth: .infinity)
            }

            SettingsCard("Presets") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(ReaderPreset.allCases, id: \.self) { preset in
                            Chip(title: preset.title, selected: settings.matches(preset)) {
                                withAnimation(.easeOut(duration: 0.2)) { settings = settings.applying(preset) }
                            }
                        }
                    }
                }
            }

            SettingsCard("Reading mode") {
                PillSelector(items: PageLayout.allCases.map { PillItem(id: $0, title: $0.title, icon: $0.icon) },
                             selection: $settings.layout)
                if settings.layout == .double {
                    ToggleRow(title: "Cover on its own", subtitle: "Shows page 1 alone so spreads line up.",
                              isOn: $settings.doubleFirstPageAlone)
                }
                if settings.layout == .continuous {
                    ToggleRow(title: "Gap between pages", isOn: $settings.pageGap)
                }
            }

            SettingsCard("Reading direction") {
                PillSelector(items: ReadingAxis.allCases.map {
                    PillItem(id: $0, title: $0.title, icon: $0 == .horizontal ? "arrow.left.and.right" : "arrow.up.and.down")
                }, selection: $settings.axis)
                if settings.axis == .horizontal {
                    PillSelector(items: HorizontalFlow.allCases.map {
                        PillItem(id: $0, title: $0.title, icon: $0 == .leftToRight ? "arrow.right" : "arrow.left")
                    }, selection: $settings.flow)
                }
            }

            SettingsCard("Reader panels", footer: "Tap the page while reading to show or hide the panels.") {
                ToggleRow(title: "Top bar", subtitle: "Back, chapter picker and settings", isOn: $settings.panels.showTopBar)
                ToggleRow(title: "Page indicator", isOn: $settings.panels.showPageIndicator)
                ToggleRow(title: "Page scrubber", isOn: $settings.panels.showScrubber)
                if settings.panels.showScrubber {
                    PillSelector(items: PanelPosition.allCases.map { PillItem(id: $0, title: $0.title) },
                                 selection: $settings.panels.scrubberPosition)
                    ToggleRow(title: "Previous / next chapter buttons", isOn: $settings.panels.showChapterButtons)
                }
                ToggleRow(title: "Auto-hide panels", isOn: $settings.panels.autoHide)
                if settings.panels.autoHide {
                    Stepper("Hide after \(settings.panels.autoHideSeconds) s",
                            value: $settings.panels.autoHideSeconds, in: 1...10)
                        .font(.app(17))
                }
            }

            SettingsCard("Screen") {
                ToggleRow(title: "Keep screen on while reading", isOn: $settings.keepScreenOn)
            }
        }
    }
}

/// A sketch of the reader: page layout plus the three on-screen panels, mirroring the real ones.
struct ReaderPanelPreview: View {
    let settings: ReaderSettings

    var body: some View {
        let p = settings.panels
        ZStack {
            RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color.black)
            pagesSketch.padding(.horizontal, 14).padding(.vertical, 90)
            VStack(spacing: 8) {
                if p.showTopBar { topBar }
                if p.showScrubber && p.scrubberPosition == .top { scrubber }
                if p.showPageIndicator { pageIndicator }
                Spacer()
                if p.showScrubber && p.scrubberPosition == .bottom { scrubber }
            }
            .padding(12)
        }
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Theme.stroke))
        .animation(.easeOut(duration: 0.2), value: settings)
    }

    private var pagesSketch: some View {
        let page = RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.28))
        return Group {
            switch (settings.layout, settings.axis) {
            case (.single, _):
                page.aspectRatio(0.7, contentMode: .fit)
            case (.double, .horizontal):
                HStack(spacing: 4) { page; page }
                    .environment(\.layoutDirection, settings.flow == .rightToLeft ? .rightToLeft : .leftToRight)
            case (.double, .vertical):
                VStack(spacing: 4) { page; page }
            case (.continuous, .vertical):
                VStack(spacing: settings.pageGap ? 8 : 0) { page; page; page }.clipped()
            case (.continuous, .horizontal):
                HStack(spacing: settings.pageGap ? 8 : 0) { page; page; page }
                    .environment(\.layoutDirection, settings.flow == .rightToLeft ? .rightToLeft : .leftToRight)
            }
        }
        .overlay(alignment: settings.axis == .horizontal ? (settings.flow == .rightToLeft ? .leading : .trailing) : .bottom) {
            Image(systemName: settings.axis == .vertical ? "arrow.down"
                  : (settings.flow == .rightToLeft ? "arrow.left" : "arrow.right"))
                .font(.system(size: 22, weight: .bold)).foregroundStyle(.white.opacity(0.7)).padding(6)
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.left").frame(width: 38, height: 38).background(panelFill, in: Circle())
            HStack {
                Text("Chapter 12").font(.app(13, .medium))
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 10))
            }
            .padding(.horizontal, 14).frame(height: 38).background(panelFill, in: Capsule())
            Image(systemName: "gearshape.fill").frame(width: 38, height: 38).background(panelFill, in: Circle())
        }
        .font(.system(size: 14)).foregroundStyle(.white)
    }

    private var pageIndicator: some View {
        Text("Page 7 of 26").font(.app(12, .medium)).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 28).background(panelFill, in: Capsule())
    }

    private var scrubber: some View {
        HStack(spacing: 8) {
            if settings.panels.showChapterButtons {
                Image(systemName: "backward.end.fill").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Capsule().fill(Color.white.opacity(0.12)).frame(height: 24)
                .overlay(alignment: .leading) { Capsule().fill(Theme.accent).frame(width: 70, height: 24) }
            if settings.panels.showChapterButtons {
                Image(systemName: "forward.end.fill").font(.system(size: 12)).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 12).frame(height: 44).background(panelFill, in: Capsule())
    }

    private var panelFill: Color { Color(white: 0.14) }
}

/// Section defaults, reached from Settings.
struct ReaderDefaultsView: View {
    @Environment(AppState.self) private var app
    @State private var kind: SourceKind = .manga

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                PillSelector(items: [PillItem(id: SourceKind.manga, title: "Manga", icon: "book.closed"),
                                     PillItem(id: SourceKind.comic, title: "Comics", icon: "text.bubble")],
                             selection: $kind)
                ReaderSettingsEditor(settings: Binding(
                    get: { app.readerSettings.settings(for: kind) },
                    set: { app.readerSettings.set($0, for: kind) }))
                Button("Reset \(kind.displayName) to defaults") {
                    app.readerSettings.set(.defaults(for: kind), for: kind)
                }
                .font(.app(16, .medium)).foregroundStyle(Theme.accent).padding(.top, 4)
            }
            .padding(16).padding(.bottom, 40)
        }
        .background(AppBackground())
        .navigationTitle("Reader")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Opened from the reader's gear. Edits this series' override; the reader updates live.
struct ReaderSeriesSettingsSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Binding var settings: ReaderSettings
    let seriesKey: ItemKey
    let kind: SourceKind

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ReaderSettingsEditor(settings: $settings)
                    VStack(spacing: 10) {
                        Button("Use these as the default for \(kind.displayName)") {
                            app.readerSettings.set(settings, for: kind)
                        }
                        Button("Reset this series to the \(kind.displayName) default") {
                            settings = app.readerSettings.settings(for: kind)
                            Task { try? await app.db.setReaderOverride(nil, for: seriesKey) }
                        }
                    }
                    .font(.app(16, .medium)).foregroundStyle(Theme.accent)
                    Text("Changes apply to this series right away and are remembered.")
                        .font(.app(13)).foregroundStyle(Theme.textSecondary)
                }
                .padding(16).padding(.bottom, 30)
            }
            .background(AppBackground())
            .navigationTitle("Reader settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onChange(of: settings) { _, new in
            Task { try? await app.db.setReaderOverride(new, for: seriesKey) }
        }
        .presentationDetents([.large])
        .presentationBackground(Theme.bgBase)
    }
}
