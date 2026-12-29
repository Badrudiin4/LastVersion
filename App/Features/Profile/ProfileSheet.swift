import SwiftUI
import ReaderCore
import ReaderPersistence

struct ProfileRow<Trailing: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    let trailing: Trailing

    init(icon: String, title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing) {
        self.icon = icon; self.title = title; self.subtitle = subtitle; self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(Theme.accent)
                .frame(width: 64, height: 64).background(Color.white.opacity(0.07), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.app(20, .medium))
                Text(subtitle).font(.app(15)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(corner: 30)
    }
}

extension ProfileRow where Trailing == Image {
    init(icon: String, title: String, subtitle: String) {
        self.init(icon: icon, title: title, subtitle: subtitle) { Image(systemName: "chevron.right") }
    }
}

struct ProfileSheet: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    HStack(spacing: 16) {
                        Image(systemName: "person").font(.system(size: 26)).foregroundStyle(.white.opacity(0.8))
                            .frame(width: 70, height: 70).background(Color.white.opacity(0.07), in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text("This device").font(.app(26, .semibold))
                            Text("Everything stays local").font(.app(15)).foregroundStyle(Theme.accent)
                        }
                        Spacer()
                    }
                    .padding(.bottom, 8)

                    NavigationLink { ExtensionsView() } label: {
                        ProfileRow(icon: "puzzlepiece.extension.fill", title: "Extensions",
                                   subtitle: "Manage sources & repositories") {
                            if app.installedSourceCount > 0 {
                                Text("\(app.installedSourceCount) installed").font(.app(14, .medium))
                                    .foregroundStyle(Theme.accentInk).padding(.horizontal, 14).frame(height: 36)
                                    .background(Theme.accent, in: Capsule())
                            } else { Image(systemName: "chevron.right") }
                        }
                    }.buttonStyle(.plain)

                    NavigationLink { DownloadsView() } label: {
                        ProfileRow(icon: "arrow.down.circle", title: "Downloads", subtitle: "Chapters saved for offline reading")
                    }.buttonStyle(.plain)

                    ProfileRow(icon: "eye", title: "Incognito Mode",
                               subtitle: "Pause history, progress and stats") {
                        Toggle("", isOn: $app.incognito).labelsHidden()
                    }

                    NavigationLink { SettingsView() } label: {
                        ProfileRow(icon: "gearshape", title: "Settings", subtitle: "Reader, appearance & network")
                    }.buttonStyle(.plain)
                }
                .padding(20)
            }
            .background(Theme.bgBase)
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

struct SettingsView: View {
    @AppStorage("reader.prefetch") private var prefetch = 3
    @AppStorage("reader.zoom.enabled") private var zoomEnabled = true
    @AppStorage("reader.zoom.doubleTap") private var doubleTapZoom = true
    @AppStorage("reader.zoom.max") private var maxZoom = 4.0
    @AppStorage("reader.smart.enabled") private var smartEnabled = false
    @AppStorage("reader.smart.fullFirst") private var smartFullFirst = true
    @AppStorage("reader.smart.fullLast") private var smartFullLast = true
    @AppStorage("reader.smart.fallback") private var smartFallback = "strips"
    @AppStorage("reader.smart.skipBlank") private var smartSkipBlank = true

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                NavigationLink { ReaderDefaultsView() } label: {
                    ProfileRow(icon: "book.pages", title: "Reader",
                               subtitle: "Reading mode, direction and on-screen panels")
                }
                .buttonStyle(.plain)

                NavigationLink { DownloadSettingsView() } label: {
                    ProfileRow(icon: "arrow.down.circle", title: "Download manager",
                               subtitle: "Wi-Fi only, storage limit, auto-delete, notifications")
                }
                .buttonStyle(.plain)

                SettingsCard("Zooming", footer: "Pinch to zoom a page, drag to look around, double-tap to zoom in and out. While zoomed, dragging moves the picture instead of turning the page.") {
                    ToggleRow(title: "Pinch to zoom", isOn: $zoomEnabled)
                    if zoomEnabled {
                        ToggleRow(title: "Double-tap to zoom", subtitle: "Panels take a moment longer to show or hide", isOn: $doubleTapZoom)
                        Stepper("Up to \(Int(maxZoom))×", value: $maxZoom, in: 2...8, step: 1).font(.app(17))
                    }
                }

                SettingsCard("Smart Panel", footer: "Zooms into one panel at a time. Tap the right side for the next panel and the left side for the previous one (the other way round when reading right to left); tap the middle for the controls. It needs the single-page layout, and you can also switch it on from the viewfinder button while reading. When the app is not sure where the panels are, it never guesses: it shows the page whole, or walks through it in strips, halves or quarters, as chosen here.") {
                    ToggleRow(title: "Smart Panel", isOn: $smartEnabled)
                    ToggleRow(title: "Show full page first", isOn: $smartFullFirst)
                    ToggleRow(title: "Show full page last", isOn: $smartFullLast)
                    ToggleRow(title: "Skip blank pages", isOn: $smartSkipBlank)
                    Picker("When a page is unclear", selection: $smartFallback) {
                        Text("Strips (follow the screen)").tag("strips")
                        Text("Whole page").tag("wholePage")
                        Text("Halves").tag("halves")
                        Text("Quarters").tag("grid")
                    }
                    .pickerStyle(.menu).font(.app(17))
                }

                SettingsCard("Loading", footer: "Higher values use more data and memory.") {
                    Stepper("Prefetch \(prefetch) pages ahead", value: $prefetch, in: 1...8)
                        .font(.app(17))
                }

                SettingsCard("Extensions & privacy",
                             footer: "Extensions are disabled until you approve what they can access. Reading history stays on this device.") {
                    Text("Manage permissions from Profile → Extensions.").font(.app(15))
                }
            }
            .padding(16).padding(.bottom, 40)
        }
        .background(AppBackground())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
