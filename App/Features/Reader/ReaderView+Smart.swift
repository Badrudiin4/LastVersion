import SwiftUI
import UIKit
import ReaderCore

// Smart Panel: the camera visits one panel at a time. The detector (ReaderCore) says where the panels are
// and how sure it is; `SmartPlanner` turns that into steps (using a fallback when it is not sure, or the
// boxes the person set by hand); `SmartNavigator` owns "which page, which step" so a tap can never be applied
// to the wrong page. This file only connects those to the screen.

/// What is known about one page: its analysis (nil if the image could not be read) and its shape.
struct SmartPageInfo {
    var analysis: PanelAnalysis?
    var aspect: Double
}

/// Everything that makes the navigator start over when it changes.
struct SmartTrigger: Hashable {
    var active: Bool
    var chapter: Int
    var pageCount: Int
    var sized: Bool
    var rightToLeft: Bool
    var fullFirst: Bool
    var fullLast: Bool
    var fallback: String
    var skipBlank: Bool
}

extension ReaderView {
    // MARK: State derived from settings

    /// Smart Panel steps through one page at a time, so it needs the single-page layout.
    var smartActive: Bool {
        smartEnabled && model.settings.layout == .single && !model.loading && model.error == nil && !model.pages.isEmpty
    }

    var readsRightToLeft: Bool {
        model.settings.axis == .horizontal && model.settings.flow == .rightToLeft
    }

    var smartOptions: SmartOptions {
        SmartOptions(fullPageFirst: smartFullFirst, fullPageLast: smartFullLast,
                     fallback: PanelFallbackMode(rawValue: smartFallbackRaw) ?? .strips, skipBlankPages: smartSkipBlank)
    }

    var smartTrigger: SmartTrigger {
        SmartTrigger(active: smartActive, chapter: model.chapterIndex, pageCount: model.pages.count,
                     sized: viewSize.width > 0, rightToLeft: readsRightToLeft, fullFirst: smartFullFirst,
                     fullLast: smartFullLast, fallback: smartFallbackRaw, skipBlank: smartSkipBlank)
    }

    /// Per chapter, direction included, so changing direction never reuses an order made for the other one.
    private func smartKey(_ page: Int) -> String {
        "\(model.chapterIndex)#\(page)#\(readsRightToLeft ? "r" : "l")"
    }

    var smartStoreKey: String { "\(model.chapter.key.sourceId)|\(model.chapter.key.url)" }

    // MARK: Pages and plans

    private func smartInfoIfKnown(_ page: Int) -> SmartPageInfo? {
        let key = smartKey(page)
        if let known = smartInfo[key] { return known }
        // An image that cannot be read is shown whole (the page itself offers "tap to retry").
        return smartFailed.contains(key) ? SmartPageInfo(analysis: nil, aspect: 0.7) : nil
    }

    func smartPlan(forPage page: Int) -> SmartPagePlan? {
        guard let info = smartInfoIfKnown(page), viewSize.width > 0, viewSize.height > 0 else { return nil }
        let manual = SmartPanelStore.shared.overrides(for: smartStoreKey)[page]
        return SmartPlanner.plan(analysis: info.analysis, manual: manual, aspect: info.aspect,
                                 viewWidth: Double(viewSize.width), viewHeight: Double(viewSize.height),
                                 rightToLeft: readsRightToLeft, options: smartOptions)
    }

    /// Analyses a page once, from the image the reader already loaded.
    func smartLoadInfo(_ page: Int) async {
        let key = smartKey(page)
        if smartInfo[key] != nil || smartFailed.contains(key) { return }
        guard model.pages.indices.contains(page) else { smartFailed.insert(key); return }
        let item = model.pages[page]
        let rtl = readsRightToLeft
        guard let request = app.gateway.imageRequest(url: item.imageURL, sourceId: model.manga.key.sourceId, headers: item.headers),
              let image = await ImageLoader.shared.image(for: request) else {
            smartFailed.insert(key)
            return
        }
        let analysis = await PanelAnalyzer.shared.analysis(for: image, key: item.imageURL.absoluteString, rightToLeft: rtl)
        smartInfo[key] = SmartPageInfo(analysis: analysis, aspect: Double(image.size.width / max(image.size.height, 1)))
    }

    // MARK: Starting, settling

    /// Smart Panel was switched on, or the chapter / direction / options changed: start again from this page.
    func smartStart() async {
        guard smartActive, viewSize.width > 0 else {
            if !smartActive, zoom > 1.01 { zoomFocus = ZoomFocus(zoom: 1, pan: .zero) }
            return
        }
        if smartEnterAtEnd { return }                  // the chapter is still moving to its last page; `smartPageChanged` follows
        smartNav = SmartNavigator(pageCount: model.pages.count)
        smartNav.land(on: model.currentPage, entry: .first)
        if let saved = SmartPanelStore.shared.position(for: smartStoreKey), saved.page == model.currentPage {
            smartResume = saved
        }
        await smartSettle()
    }

    /// The person moved to another page (swipe, slider, a new chapter): follow, starting at that page's first
    /// step, or its last when the chapter was entered from its end.
    func smartPageChanged() {
        guard smartActive else { return }
        if smartNav.pageCount != model.pages.count { smartNav = SmartNavigator(pageCount: model.pages.count) }
        guard smartNav.page != model.currentPage || smartEntry == .last else { return }
        let entry = smartEntry
        smartEntry = .first
        smartNav.land(on: model.currentPage, entry: entry)
        Task { await smartSettle() }
    }

    /// The current page's plan is needed: load it, settle the navigator on its step, point the camera.
    func smartSettle() async {
        let page = smartNav.page
        await smartLoadInfo(page)
        guard smartActive, page == smartNav.page, let plan = smartPlan(forPage: page) else { return }
        if let resume = smartResume, resume.page == page {
            smartResume = nil
            smartNav.place(page: page, step: plan.step(forPanel: resume.panelToResume(rightToLeft: readsRightToLeft)))
        } else {
            smartNav.planArrived(forPage: page, stepCount: plan.steps.count)
        }
        if plan.isSkipped {                                         // a blank page: carry on the way we were going
            await smartAdvance(smartNav.lastDirection)
            return
        }
        try? await Task.sleep(for: .seconds(0.2))                   // let the page settle before the camera moves
        guard page == smartNav.page, smartActive else { return }
        smartApplyCamera()
        smartSave()
        for next in [page + 1, page + 2, page - 1] where model.pages.indices.contains(next) {
            await smartLoadInfo(next)                               // so the next tap is instant
        }
    }

    /// Points the camera at the navigator's current step.
    func smartApplyCamera() {
        let page = smartNav.page
        guard let plan = smartPlan(forPage: page), !plan.steps.isEmpty, let info = smartInfoIfKnown(page) else { return }
        let step = min(smartNav.step, plan.steps.count - 1)
        smartPanelIndex = plan.panelIndex(forStep: step)
        switch plan.steps[step] {
        case .page:
            zoomFocus = ZoomFocus(zoom: 1, pan: .zero)
        case .panel(let index):
            guard plan.panels.indices.contains(index) else { return }
            let framing = PanelGeometry.framing(for: plan.panels[index], aspect: info.aspect,
                                                viewWidth: Double(viewSize.width), viewHeight: Double(viewSize.height))
            zoomFocus = ZoomFocus(zoom: CGFloat(framing.zoom), pan: CGSize(width: framing.panX, height: framing.panY))
        }
    }

    /// The screen changed shape (rotation, split view): the same panel, framed for the new size.
    func smartReframe() {
        guard smartActive else {
            if zoom > 1.01 { zoomReset &+= 1 }
            return
        }
        let page = smartNav.page
        guard let plan = smartPlan(forPage: page) else { return }
        smartNav.place(page: page, step: plan.step(forPanel: smartPanelIndex))
        smartApplyCamera()
    }

    func smartSave() {
        guard !app.incognito, smartActive, let plan = smartPlan(forPage: smartNav.page) else { return }
        SmartPanelStore.shared.save(
            SmartPosition(page: smartNav.page, panel: plan.panelIndex(forStep: smartNav.step),
                          rightToLeft: readsRightToLeft, movedBackward: smartNav.lastDirection < 0),
            for: smartStoreKey)
    }

    // MARK: Moving

    /// A tap on the next (+1) or previous (-1) side.
    func smartTap(_ direction: Int) {
        guard smartActive else { return }
        if model.panelsVisible { withAnimation { model.panelsVisible = false } }
        if smartTurning {                                           // a page is mid-turn: do this tap right after it
            if smartQueued.count < 3 { smartQueued.append(direction) }
            return
        }
        Task { await smartAdvance(direction) }
    }

    func smartAdvance(_ direction: Int) async {
        for _ in 0..<4 {
            let outcome = smartNav.move(direction) { smartPlan(forPage: $0)?.steps.count }
            switch outcome {
            case .waitForPlan(let page):
                await smartLoadInfo(page)
                if smartPlan(forPage: page) == nil { return }       // still nothing to go on (no size yet)
            case .focus:
                smartApplyCamera()
                smartSave()
                return
            case .turn(let target, _):
                await smartTurn(to: target)
                return
            case .edge(let edge):
                smartReachedEnd(edge)
                return
            }
        }
    }

    /// Pull the camera back, slide to the other page, then settle on its first (or last) step.
    private func smartTurn(to target: Int) async {
        smartTurning = true
        if zoom > 1.01 {
            zoomFocus = ZoomFocus(zoom: 1, pan: .zero)
            try? await Task.sleep(for: .seconds(0.3))
        }
        if smartNav.page == target {
            withAnimation(.easeInOut(duration: 0.3)) { model.spreadID = target }   // single layout: one page per spread
            await smartSettle()
        }
        smartTurning = false
        let queued = smartQueued
        smartQueued = []
        for direction in queued { await smartAdvance(direction) }
    }

    /// No page beyond: carry on into the neighbouring chapter, or say so.
    private func smartReachedEnd(_ direction: Int) {
        let chapter = model.chapterIndex + direction
        guard model.chapters.indices.contains(chapter) else {
            showToast(direction > 0 ? "Last page" : "First page")
            return
        }
        smartEntry = direction < 0 ? .last : .first
        smartEnterAtEnd = direction < 0
        jump(toChapter: chapter)
    }

    // MARK: Switching it on and off, toast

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
        if share > 0.7 { smartTap(rtl ? -1 : 1) }
        else if share < 0.3 { smartTap(rtl ? 1 : -1) }
        else { togglePanels() }
    }
}
