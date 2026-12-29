import Foundation

/// One stop of the camera on a page.
public enum SmartStep: Equatable, Hashable, Sendable {
    /// The whole page.
    case page
    /// The panel with this index in the page's list of panels.
    case panel(Int)
}

public struct SmartOptions: Equatable, Sendable {
    public var fullPageFirst: Bool
    public var fullPageLast: Bool
    public var fallback: PanelFallbackMode
    /// Blank pages are passed over when stepping with Smart Panel (they can still be reached by swiping).
    public var skipBlankPages: Bool

    public init(fullPageFirst: Bool = true, fullPageLast: Bool = true, fallback: PanelFallbackMode = .strips,
                skipBlankPages: Bool = true) {
        self.fullPageFirst = fullPageFirst; self.fullPageLast = fullPageLast
        self.fallback = fallback; self.skipBlankPages = skipBlankPages
    }
}

/// Everything Smart Panel does on one page: where the camera goes, and in what order.
public struct SmartPagePlan: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// Panels found by the detector, at this confidence.
        case detected(PanelMode, confidence: Double)
        /// The person drew or re-ordered the boxes.
        case manual
        /// Detection was not sure, so the page is walked through in strips, halves or quarters.
        case fallback(PanelFallbackMode)
        /// No panels: the page is shown whole.
        case wholePage
        case blank
    }

    public var panels: [PanelRect]
    public var steps: [SmartStep]
    public var source: Source

    /// Zero steps: the page is skipped.
    public var isSkipped: Bool { steps.isEmpty }

    public func panelIndex(forStep step: Int) -> Int? {
        guard steps.indices.contains(step), case .panel(let index) = steps[step] else { return nil }
        return index
    }

    /// The step that shows `panel` (or the whole page for nil), clamped to the page's steps.
    public func step(forPanel panel: Int?) -> Int {
        guard !steps.isEmpty else { return 0 }
        if let panel, let found = steps.firstIndex(of: .panel(panel)) { return found }
        return steps.firstIndex(of: .page) ?? 0
    }
}

public enum SmartPlanner {
    /// - Parameters:
    ///   - analysis: what the detector found, nil if the page could not be analysed.
    ///   - manual: boxes the person set for this page; they win over everything else.
    public static func plan(analysis: PanelAnalysis?, manual: [PanelRect]?, aspect: Double, viewWidth: Double,
                            viewHeight: Double, rightToLeft: Bool, options: SmartOptions) -> SmartPagePlan {
        func steps(for panels: [PanelRect]) -> [SmartStep] {
            guard !panels.isEmpty else { return [.page] }
            var result: [SmartStep] = []
            if options.fullPageFirst { result.append(.page) }
            result += panels.indices.map { SmartStep.panel($0) }
            if options.fullPageLast { result.append(.page) }
            return result
        }

        if let manual, !manual.isEmpty {
            return SmartPagePlan(panels: manual, steps: steps(for: manual), source: .manual)
        }
        if let analysis, analysis.isBlank {
            return SmartPagePlan(panels: [], steps: options.skipBlankPages ? [] : [.page], source: .blank)
        }
        if let analysis, analysis.hasUsablePanels {
            return SmartPagePlan(panels: analysis.panels, steps: steps(for: analysis.panels),
                                 source: .detected(analysis.mode, confidence: analysis.confidence))
        }
        let fallback = PanelFallback.panels(mode: options.fallback, aspect: aspect, viewWidth: viewWidth,
                                            viewHeight: viewHeight, rightToLeft: rightToLeft)
        if fallback.isEmpty { return SmartPagePlan(panels: [], steps: [.page], source: .wholePage) }
        // Pieces of a page that has no layout of its own are walked through directly: no extra "whole page" stops.
        var fallbackSteps = fallback.indices.map { SmartStep.panel($0) }
        if options.fullPageFirst { fallbackSteps.insert(.page, at: 0) }
        if options.fullPageLast { fallbackSteps.append(.page) }
        return SmartPagePlan(panels: fallback, steps: fallbackSteps, source: .fallback(options.fallback))
    }
}

/// Where Smart Panel is in a chapter, and what a tap does next. It owns the position (page and step together),
/// so a step can never be applied to the wrong page, and it never has to wait for anything itself: when the
/// plan of a page is not known yet it says so, and the caller asks again once it is.
public struct SmartNavigator: Equatable, Sendable {
    public enum Entry: Equatable, Sendable { case first, last }

    public enum Outcome: Equatable, Sendable {
        /// The plan of this page is not known yet: analyse it, then call `move` again.
        case waitForPlan(page: Int)
        /// The camera moves to another step of the same page.
        case focus(page: Int, step: Int)
        /// Another page comes into view; the camera starts at its first or last step.
        case turn(to: Int, entry: Entry)
        /// There is no page in that direction.
        case edge(direction: Int)
    }

    public private(set) var page: Int
    public private(set) var step: Int
    public let pageCount: Int
    /// The last direction moved in (+1 or -1); lets a blank page found afterwards be passed in the same direction.
    public private(set) var lastDirection: Int = 1
    private var pendingEntry: Entry?

    public init(pageCount: Int, page: Int = 0, step: Int = 0) {
        self.pageCount = max(0, pageCount)
        self.page = min(max(0, page), max(0, pageCount - 1))
        self.step = max(0, step)
    }

    /// The person changed page by other means (a swipe, the slider, a new chapter). The step is decided once
    /// the page's plan is known.
    public mutating func land(on newPage: Int, entry: Entry = .first) {
        page = min(max(0, newPage), max(0, pageCount - 1))
        step = 0
        pendingEntry = entry
    }

    /// Puts the camera on a known step of a page (restoring a saved position).
    public mutating func place(page newPage: Int, step newStep: Int) {
        page = min(max(0, newPage), max(0, pageCount - 1))
        step = max(0, newStep)
        pendingEntry = nil
    }

    /// The page's plan became known: settle on its first or last step if that was pending. Returns the step
    /// to show, or nil when this plan is for a page that is no longer current.
    @discardableResult
    public mutating func planArrived(forPage plannedPage: Int, stepCount: Int) -> Int? {
        guard plannedPage == page else { return nil }
        if let entry = pendingEntry {
            step = entry == .first ? 0 : max(0, stepCount - 1)
            pendingEntry = nil
        }
        step = min(step, max(0, stepCount - 1))
        return step
    }

    /// Next (+1) or previous (-1). `stepCount` gives the number of steps of a page, or nil if not known yet;
    /// 0 means "skip this page".
    public mutating func move(_ direction: Int, stepCount: (Int) -> Int?) -> Outcome {
        let direction = direction >= 0 ? 1 : -1
        lastDirection = direction
        guard pageCount > 0 else { return .edge(direction: direction) }
        guard let count = stepCount(page) else { return .waitForPlan(page: page) }
        planArrived(forPage: page, stepCount: count)

        let next = step + direction
        if (0..<count).contains(next) {
            step = next
            return .focus(page: page, step: next)
        }

        // Past the edge of this page: on to the next one that is not skipped.
        var target = page + direction
        while true {
            guard (0..<pageCount).contains(target) else { return .edge(direction: direction) }
            let entry: Entry = direction > 0 ? .first : .last
            guard let targetCount = stepCount(target) else {
                land(on: target, entry: entry)
                return .turn(to: target, entry: entry)
            }
            if targetCount == 0 { target += direction; continue }                // blank: pass over it
            land(on: target, entry: entry)
            planArrived(forPage: target, stepCount: targetCount)
            return .turn(to: target, entry: entry)
        }
    }
}
