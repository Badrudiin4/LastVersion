import SwiftUI
import UIKit
import Observation
import ReaderCore
import ReaderPersistence

@Observable
final class ReaderModel {
    let manga: Manga
    let chapters: [Chapter]            // reading order, oldest first
    var chapterIndex: Int
    var settings: ReaderSettings
    var pages: [Page] = []
    var loading = true
    var error: String?
    var spreadID: Int? = 0
    var lastPage = 0
    var panelsVisible = true
    var sessionStart = Date()

    init(manga: Manga, chapters: [Chapter], startIndex: Int, settings: ReaderSettings) {
        self.manga = manga; self.chapters = chapters
        self.chapterIndex = startIndex; self.settings = settings
    }

    var chapter: Chapter { chapters[chapterIndex] }
    var spreads: [[Int]] {
        SpreadBuilder.spreads(pageCount: pages.count, layout: settings.layout, firstAlone: settings.doubleFirstPageAlone)
    }
    var currentPage: Int {
        guard let s = spreadID, spreads.indices.contains(s) else { return 0 }
        return spreads[s].first ?? 0
    }
}

struct ReaderView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("reader.prefetch") private var prefetch = 3
    @AppStorage("reader.zoom.enabled") private var zoomEnabled = true
    @AppStorage("reader.zoom.doubleTap") private var doubleTapZoom = true
    @AppStorage("reader.zoom.max") private var maxZoom = 4.0
    @State private var zoom: CGFloat = 1
    @State private var zoomReset = 0
    @State private var zoomFocus: ZoomFocus?
    @AppStorage("reader.smart.enabled") private var smartEnabled = false
    @AppStorage("reader.smart.fullFirst") private var smartFullFirst = true
    @AppStorage("reader.smart.fullLast") private var smartFullLast = true
    @State private var viewSize: CGSize = .zero
    @State private var smartPages: [String: SmartPage] = [:]
    @State private var smartStep = 0
    @State private var smartEdge = SmartEdge.first
    @State private var smartBusy = false
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var model: ReaderModel
    @State private var showSettings = false
    @State private var hideTask: Task<Void, Never>?
    @State private var verifying: VerifyRequest?
    let kind: SourceKind

    init(manga: Manga, chapters: [Chapter], startIndex: Int, kind: SourceKind, settings: ReaderSettings) {
        _model = State(initialValue: ReaderModel(manga: manga, chapters: chapters,
                                                 startIndex: startIndex, settings: settings))
        self.kind = kind
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if model.loading {
                ProgressView().tint(Theme.accent).scaleEffect(1.4)
            } else if let error = model.error {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 34)).foregroundStyle(Theme.accent)
                    Text(error).font(.app(15)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                    if app.challengedSources[model.chapter.key.sourceId] != nil {
                        Button("Verify access") { startVerification() }
                            .font(.app(16, .semibold)).foregroundStyle(Theme.accentInk)
                            .padding(.horizontal, 24).frame(height: 46).background(Theme.accent, in: Capsule())
                    }
                    Button("Try again") { Task { await loadChapter() } }
                        .font(.app(16, .semibold))
                        .foregroundStyle(app.challengedSources[model.chapter.key.sourceId] != nil ? Color.white : Theme.accentInk)
                        .padding(.horizontal, 24).frame(height: 46)
                        .background(app.challengedSources[model.chapter.key.sourceId] != nil ? Color.white.opacity(0.1) : Theme.accent,
                                    in: Capsule())
                }
                .padding(32)
            } else {
                pagesView
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
            }
            panels
            if let toast {
                VStack {
                    Spacer()
                    Text(toast).font(.app(20, .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 24).frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                        .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .padding(.horizontal, 16).padding(.bottom, 34)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .statusBarHidden(!model.panelsVisible)
        .task(id: model.chapterIndex) { await loadChapter() }
        .task(id: SmartKey(page: model.currentPage, chapter: model.chapterIndex, active: smartActive,
                           first: smartFullFirst, last: smartFullLast, count: model.pages.count,
                           sized: viewSize.width > 0)) { await smartArrive() }
        .verificationSheet($verifying)
        .onChange(of: app.verifyEpoch) { _, _ in
            if model.error != nil { Task { await loadChapter() } }     // a browser check was just passed
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = model.settings.keepScreenOn
            model.sessionStart = Date()
            kickAutoHide()
        }
        .onDisappear {
            flushReadingTime()
            UIApplication.shared.isIdleTimerDisabled = false
            let key = model.chapter.key
            let finished = !model.pages.isEmpty && model.lastPage >= model.pages.count - 1
            let downloads = app.downloads
            Task { await downloads.chapterClosed(key, finished: finished) }
        }
        .onChange(of: zoom > 1.01) { _, zoomedIn in
            if zoomedIn, model.panelsVisible { withAnimation { model.panelsVisible = false } }   // room to look
        }
        .onChange(of: model.spreadID) { _, _ in
            zoomReset &+= 1
            model.lastPage = model.currentPage
            persistProgress()
            prefetchAhead()
        }
        .onChange(of: model.settings.layout) { _, _ in realignAfterLayoutChange() }
        .onChange(of: model.settings.doubleFirstPageAlone) { _, _ in realignAfterLayoutChange() }
        .onChange(of: model.settings.keepScreenOn) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.sessionStart = Date() } else { flushReadingTime() }
        }
        .sheet(isPresented: $showSettings) {
            ReaderSeriesSettingsSheet(settings: $model.settings, seriesKey: model.manga.key, kind: kind)
        }
    }

    // MARK: Pages

    private var pagesView: some View {
        GeometryReader { geo in
            let s = model.settings
            let axis: Axis = s.axis == .horizontal ? .horizontal : .vertical
            let paged = s.layout != .continuous
            ScrollView(axis == .horizontal ? Axis.Set.horizontal : Axis.Set.vertical, showsIndicators: false) {
                AxisStack(axis: axis, spacing: (!paged && s.pageGap) ? 8 : 0) {
                    ForEach(Array(model.spreads.enumerated()), id: \.offset) { index, spread in
                        SpreadView(pages: spread.map { model.pages[$0] }, sourceId: model.manga.key.sourceId,
                                   axis: axis, paged: paged, size: geo.size)
                            .id(index)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $model.spreadID)
            .pagedIf(paged)
            .scrollDisabled(zoom > 1.01 && !(axis == .vertical && !paged))   // zoomed: drags pan the picture
            .modifier(PinchZoom(zoom: $zoom, enabled: zoomEnabled, doubleTapZooms: doubleTapZoom && !smartActive,
                                maxZoom: CGFloat(maxZoom), verticalScrolls: axis == .vertical && !paged,
                                size: geo.size, resetToken: zoomReset, focus: $zoomFocus))
            .gesture(SpatialTapGesture().onEnded { handleTap(at: $0.location, in: geo.size) })
            .onChange(of: geo.size, initial: true) { _, new in viewSize = new }
            .environment(\.layoutDirection, s.axis == .horizontal && s.flow == .rightToLeft ? .rightToLeft : .leftToRight)
        }
    }

    // MARK: Panels

    @ViewBuilder private var panels: some View {
        let p = model.settings.panels
        VStack(spacing: 10) {
            if p.showTopBar { topBar }
            if p.showScrubber && p.scrubberPosition == .top { scrubber }
            if p.showPageIndicator && !model.pages.isEmpty { pageIndicator }
            Spacer()
            if p.showScrubber && p.scrubberPosition == .bottom { scrubber }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .opacity(model.panelsVisible ? 1 : 0)
        .allowsHitTesting(model.panelsVisible)
        .animation(.easeOut(duration: 0.2), value: model.panelsVisible)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold))
                    .frame(width: 54, height: 54).panelBackground(Circle())
            }
            Menu {
                ForEach(Array(model.chapters.enumerated()), id: \.offset) { i, c in
                    Button(c.name) { jump(toChapter: i) }
                }
            } label: {
                HStack(spacing: 12) {
                    ProgressRing(fraction: pageFraction)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.chapter.name).font(.app(17, .medium)).lineLimit(1)
                        Text("Chapter \(model.chapterIndex + 1) of \(model.chapters.count)")
                            .font(.app(13)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 16).frame(height: 54).panelBackground(Capsule())
            }
            Menu {
                Toggle("Smart Panel", isOn: Binding(get: { smartEnabled }, set: { setSmart($0) }))
                Divider()
                Toggle("Show full page first", isOn: $smartFullFirst)
                Toggle("Show full page last", isOn: $smartFullLast)
            } label: {
                Image(systemName: smartEnabled ? "viewfinder.circle.fill" : "viewfinder")
                    .font(.system(size: 22)).foregroundStyle(smartEnabled ? Theme.accent : .white)
                    .frame(width: 54, height: 54).panelBackground(Circle())
            }
            .accessibilityLabel("Smart Panel")
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 20))
                    .frame(width: 54, height: 54).panelBackground(Circle())
            }
        }
        .foregroundStyle(.white)
    }

    private var pageIndicator: some View {
        Text("Page \(model.currentPage + 1) of \(model.pages.count)")
            .font(.app(15, .medium)).foregroundStyle(.white)
            .padding(.horizontal, 18).frame(height: 38).panelBackground(Capsule())
    }

    private var scrubber: some View {
        let showButtons = model.settings.panels.showChapterButtons
        let reversed = model.settings.axis == .horizontal && model.settings.flow == .rightToLeft
        return HStack(spacing: 10) {
            if showButtons {
                chapterButton("backward.end.fill", enabled: model.chapterIndex > 0) { jump(toChapter: model.chapterIndex - 1) }
            }
            Scrubber(value: Binding(
                        get: { model.spreadID ?? 0 },
                        set: { model.spreadID = $0; kickAutoHide() }),
                     count: max(model.spreads.count, 1), reversed: reversed)
            if showButtons {
                chapterButton("forward.end.fill", enabled: model.chapterIndex < model.chapters.count - 1) { jump(toChapter: model.chapterIndex + 1) }
            }
        }
        .padding(10).frame(height: 76).panelBackground(RoundedRectangle(cornerRadius: 34, style: .continuous))
    }

    private func chapterButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18))
                .foregroundStyle(enabled ? .white : Theme.textSecondary.opacity(0.5))
                .frame(width: 54, height: 54).background(Color.white.opacity(0.06), in: Circle())
        }
        .disabled(!enabled)
    }

    private var pageFraction: Double {
        model.pages.count > 1 ? Double(model.currentPage) / Double(model.pages.count - 1) : 0
    }

    // MARK: Behaviour

    private func togglePanels() {
        withAnimation { model.panelsVisible.toggle() }
        if model.panelsVisible { kickAutoHide() }
    }

    private func kickAutoHide() {
        hideTask?.cancel()
        let p = model.settings.panels
        guard p.autoHide, model.panelsVisible else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(p.autoHideSeconds))
            if !Task.isCancelled { withAnimation { model.panelsVisible = false } }
        }
    }

    private func jump(toChapter index: Int) {
        guard model.chapters.indices.contains(index), index != model.chapterIndex else { return }
        flushReadingTime()
        model.chapterIndex = index           // .task(id:) loads the new chapter
    }

    private func startVerification() {
        Task { verifying = try? await app.makeVerifyRequest(sourceId: model.chapter.key.sourceId) }
    }

    private func loadChapter() async {
        model.loading = true
        model.error = nil
        model.pages = []
        do {
            let pages = try await app.gateway.pages(of: model.chapter.key)
            model.pages = pages.sorted { $0.index < $1.index }
            if model.pages.isEmpty { model.error = "This chapter has no pages." }
        } catch {
            model.error = describe(error)
        }
        model.loading = false
        model.lastPage = 0
        if let saved = try? await app.db.readingProgress(chapter: model.chapter.key),
           !saved.completed, saved.pageIndex > 0, saved.pageIndex < model.pages.count {
            await Task.yield()
            model.lastPage = saved.pageIndex
            model.spreadID = SpreadBuilder.spreadIndex(containing: saved.pageIndex, in: model.spreads)
        } else {
            model.spreadID = 0
        }
        model.sessionStart = Date()
    }

    private func realignAfterLayoutChange() {
        model.spreadID = SpreadBuilder.spreadIndex(containing: model.lastPage, in: model.spreads)
    }

    /// Incognito: nothing is written.
    private func persistProgress() {
        guard !app.incognito, !model.pages.isEmpty else { return }
        let key = model.chapter.key, page = model.lastPage, count = model.pages.count
        Task { try? await app.db.saveReadingProgress(chapter: key, pageIndex: page, pageCount: count) }
    }

    private func flushReadingTime() {
        let seconds = min(Int(Date().timeIntervalSince(model.sessionStart)), 1200)   // cap idle stretches
        model.sessionStart = Date()
        guard !app.incognito, seconds > 0, !model.pages.isEmpty else { return }
        let key = model.manga.key
        Task { try? await app.db.addReadingTime(manga: key, seconds: seconds) }
    }

    private func prefetchAhead() {
        let start = model.lastPage + 1
        let end = min(model.pages.count, start + max(prefetch, 0))
        guard start < end else { return }
        for page in model.pages[start..<end] {
            guard let request = app.gateway.imageRequest(url: page.imageURL, sourceId: model.manga.key.sourceId,
                                                         headers: page.headers) else { continue }
            Task { _ = await ImageLoader.shared.image(for: request) }
        }
    }
}

// MARK: - Pieces

private extension View {
    func panelBackground<S: Shape>(_ shape: S) -> some View {
        background(Color.black.opacity(0.72), in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(Theme.stroke, lineWidth: 1))
    }

    @ViewBuilder func pagedIf(_ paged: Bool) -> some View {
        if paged { scrollTargetBehavior(.paging) } else { self }
    }
}

struct AxisStack<Content: View>: View {
    let axis: Axis
    let spacing: CGFloat
    let content: Content

    init(axis: Axis, spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.axis = axis; self.spacing = spacing; self.content = content()
    }

    var body: some View {
        if axis == .vertical { LazyVStack(spacing: spacing) { content } }
        else { LazyHStack(spacing: spacing) { content } }
    }
}

struct SpreadView: View {
    let pages: [Page]
    let sourceId: String
    let axis: Axis
    let paged: Bool
    let size: CGSize

    var body: some View {
        if paged {
            Group {
                if axis == .horizontal {
                    HStack(spacing: 0) { ForEach(pages, id: \.index) { ReaderPageImage(page: $0, sourceId: sourceId, fill: true) } }
                } else {
                    VStack(spacing: 0) { ForEach(pages, id: \.index) { ReaderPageImage(page: $0, sourceId: sourceId, fill: true) } }
                }
            }
            .frame(width: size.width, height: size.height)
        } else if axis == .vertical {
            ReaderPageImage(page: pages[0], sourceId: sourceId, fill: false).frame(width: size.width)
        } else {
            ReaderPageImage(page: pages[0], sourceId: sourceId, fill: false).frame(height: size.height)
        }
    }
}

struct ReaderPageImage: View {
    @Environment(AppState.self) private var app
    let page: Page
    let sourceId: String
    let fill: Bool
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Button { failed = false; attempt += 1 } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise")
                        Text("Tap to retry").font(.app(13))
                    }
                    .foregroundStyle(Theme.textSecondary)
                }
            } else {
                ProgressView().tint(Theme.accent)
            }
        }
        .frame(maxWidth: fill ? .infinity : nil, maxHeight: fill ? .infinity : nil)
        .frame(minHeight: (!fill && image == nil) ? 420 : nil)
        .task(id: "\(page.imageURL.absoluteString)#\(attempt)#\(app.runtimeEpoch)") {
            guard let request = app.gateway.imageRequest(url: page.imageURL, sourceId: sourceId, headers: page.headers) else {
                failed = true; return
            }
            if let loaded = await ImageLoader.shared.image(for: request) { image = loaded } else { failed = true }
        }
    }
}

struct ProgressRing: View {
    let fraction: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: 4)
            Circle().trim(from: 0, to: max(0.02, fraction))
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 30, height: 30)
    }
}

/// Draggable page scrubber. `reversed` fills from the right for right-to-left reading.
struct Scrubber: View {
    @Binding var value: Int
    let count: Int
    let reversed: Bool

    var body: some View {
        GeometryReader { geo in
            let fraction = count > 1 ? Double(value) / Double(count - 1) : 1
            ZStack(alignment: reversed ? .trailing : .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(Theme.accent)
                    .frame(width: max(geo.size.height, geo.size.width * fraction))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard count > 1, geo.size.width > 0 else { return }
                var t = Double(drag.location.x / geo.size.width)
                if reversed { t = 1 - t }
                value = min(count - 1, max(0, Int((t * Double(count - 1)).rounded())))
            })
        }
        .frame(height: 54)
    }
}

// MARK: - Smart Panel

/// What the page looks like to Smart Panel: where its panels are and how wide the picture is.
struct SmartPage {
    var panels: [PanelRect]
    var aspect: Double
}

enum SmartStep: Equatable {
    case page
    case panel(Int)
}

enum SmartEdge { case first, last }

struct SmartKey: Hashable {
    var page: Int
    var chapter: Int
    var active: Bool
    var first: Bool
    var last: Bool
    var count: Int
    var sized: Bool
}

extension ReaderView {
    /// Smart Panel steps through one page at a time, so it needs the single-page layout.
    var smartActive: Bool {
        smartEnabled && model.settings.layout == .single && !model.loading && model.error == nil
    }

    private var readsRightToLeft: Bool {
        model.settings.axis == .horizontal && model.settings.flow == .rightToLeft
    }

    func setSmart(_ on: Bool) {
        smartEnabled = on
        if on, model.settings.layout != .single {
            showToast("Smart panel needs single-page layout")
        } else {
            showToast(on ? "Smart panel on" : "Smart panel off")
        }
    }

    func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { toast = text }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { withAnimation(.easeIn(duration: 0.25)) { toast = nil } }
        }
    }

    /// Taps: with Smart Panel the outer thirds go to the next and previous panel, the middle shows the
    /// controls. Without it, any tap shows or hides the controls.
    func handleTap(at point: CGPoint, in size: CGSize) {
        guard smartActive, size.width > 0 else { togglePanels(); return }
        let share = point.x / size.width
        let rtl = readsRightToLeft
        if share > 0.7 { Task { await smartMove(rtl ? -1 : 1) } }
        else if share < 0.3 { Task { await smartMove(rtl ? 1 : -1) } }
        else { togglePanels() }
    }

    func smartSteps(for page: SmartPage) -> [SmartStep] {
        guard !page.panels.isEmpty else { return [.page] }
        var steps: [SmartStep] = []
        if smartFullFirst { steps.append(.page) }
        steps += page.panels.indices.map { SmartStep.panel($0) }
        if smartFullLast { steps.append(.page) }
        return steps
    }

    /// Finds the panels of a page (once) from the image the reader already loaded.
    func smartPage(at index: Int) async -> SmartPage? {
        let key = "\(model.chapterIndex)#\(index)"
        if let known = smartPages[key] { return known }
        guard model.pages.indices.contains(index) else { return nil }
        let page = model.pages[index]
        guard let request = app.gateway.imageRequest(url: page.imageURL, sourceId: model.manga.key.sourceId,
                                                     headers: page.headers),
              let image = await ImageLoader.shared.image(for: request) else { return nil }
        let panels = await PanelAnalyzer.shared.panels(for: image, key: page.imageURL.absoluteString,
                                                       rightToLeft: readsRightToLeft)
        let result = SmartPage(panels: panels, aspect: Double(image.size.width / max(image.size.height, 1)))
        smartPages[key] = result
        return result
    }

    /// Moves the camera to a step of the page: the whole page, or one panel.
    func smartFocus(_ step: SmartStep, on page: SmartPage) {
        switch step {
        case .page:
            zoomFocus = ZoomFocus(zoom: 1, pan: .zero)
        case .panel(let index):
            guard page.panels.indices.contains(index), viewSize.width > 0 else { return }
            let framing = PanelGeometry.framing(for: page.panels[index], aspect: page.aspect,
                                                viewWidth: Double(viewSize.width), viewHeight: Double(viewSize.height))
            zoomFocus = ZoomFocus(zoom: CGFloat(framing.zoom), pan: CGSize(width: framing.panX, height: framing.panY))
        }
    }

    /// A page came into view (or Smart Panel was switched on or off): start at its first step, or its last
    /// when the person came back from the next page.
    @MainActor func smartArrive() async {
        guard smartActive, viewSize.width > 0, !model.pages.isEmpty else {
            if !smartActive, zoom > 1.01 { zoomFocus = ZoomFocus(zoom: 1, pan: .zero) }
            return
        }
        let index = model.currentPage
        guard let page = await smartPage(at: index), !Task.isCancelled else { return }
        let steps = smartSteps(for: page)
        smartStep = smartEdge == .last ? steps.count - 1 : 0
        smartEdge = .first
        if steps[smartStep] != .page || zoom > 1.01 {
            try? await Task.sleep(for: .seconds(0.2))                  // let the page settle first
            guard !Task.isCancelled else { return }
            smartFocus(steps[smartStep], on: page)
        }
        if model.pages.indices.contains(index + 1) { _ = await smartPage(at: index + 1) }   // so the next tap is instant
    }

    /// Next (+1) or previous (-1) step: the next panel, or the next page when this page's steps run out.
    @MainActor func smartMove(_ direction: Int) async {
        guard smartActive, !smartBusy else { return }
        if model.panelsVisible { withAnimation { model.panelsVisible = false } }
        let index = model.currentPage
        let page = await smartPage(at: index) ?? SmartPage(panels: [], aspect: 0)
        let steps = smartSteps(for: page)
        let next = smartStep + direction
        if steps.indices.contains(next) {
            smartStep = next
            smartFocus(steps[next], on: page)
            return
        }

        let target = index + direction
        guard model.pages.indices.contains(target) else {
            let chapter = model.chapterIndex + direction
            if model.chapters.indices.contains(chapter) { jump(toChapter: chapter) }
            else { showToast(direction > 0 ? "Last page" : "First page") }
            return
        }
        smartBusy = true
        defer { Task { try? await Task.sleep(for: .seconds(0.35)); smartBusy = false } }
        smartEdge = direction > 0 ? .first : .last
        if zoom > 1.01 {                                               // pull back, then turn the page
            smartFocus(.page, on: page)
            try? await Task.sleep(for: .seconds(0.3))
        }
        withAnimation(.easeInOut(duration: 0.3)) { model.spreadID = target }
    }
}
