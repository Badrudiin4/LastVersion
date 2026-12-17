import Foundation

public enum PageLayout: String, Codable, Sendable, CaseIterable {
    case single, double, continuous
    public var title: String {
        switch self {
        case .single: return "Single"
        case .double: return "Double"
        case .continuous: return "Continuous"
        }
    }
}

public enum ReadingAxis: String, Codable, Sendable, CaseIterable {
    case horizontal, vertical
    public var title: String { self == .horizontal ? "Horizontal" : "Vertical" }
}

public enum HorizontalFlow: String, Codable, Sendable, CaseIterable {
    case leftToRight, rightToLeft
    public var title: String { self == .leftToRight ? "Left to right" : "Right to left" }
}

public enum PanelPosition: String, Codable, Sendable, CaseIterable {
    case top, bottom
    public var title: String { self == .top ? "Top" : "Bottom" }
}

/// The reader's on-screen control panels: top bar, page indicator, scrubber.
public struct ReaderPanelSettings: Codable, Equatable, Sendable {
    public var showTopBar = true
    public var showPageIndicator = true
    public var showScrubber = true
    public var scrubberPosition: PanelPosition = .bottom
    public var showChapterButtons = true
    public var autoHide = true
    public var autoHideSeconds = 3
    public init() {}
}

public enum ReaderPreset: String, CaseIterable, Sendable {
    case manga, comic, webtoon
    public var title: String { rawValue.capitalized }
}

public struct ReaderSettings: Codable, Equatable, Sendable {
    public var layout: PageLayout = .single
    public var axis: ReadingAxis = .horizontal
    /// Only meaningful when `axis` is horizontal.
    public var flow: HorizontalFlow = .rightToLeft
    /// Double-page mode: show the cover on its own so spreads line up.
    public var doubleFirstPageAlone = true
    /// Continuous mode: small gap between pages.
    public var pageGap = false
    public var keepScreenOn = true
    public var panels = ReaderPanelSettings()

    public init() {}

    public static func defaults(for kind: SourceKind) -> ReaderSettings {
        var s = ReaderSettings()
        s.flow = kind == .manga ? .rightToLeft : .leftToRight
        return s
    }

    /// Applies a preset's layout, direction and flow, keeping panel and screen preferences.
    public func applying(_ preset: ReaderPreset) -> ReaderSettings {
        var s = self
        switch preset {
        case .manga: s.layout = .single; s.axis = .horizontal; s.flow = .rightToLeft
        case .comic: s.layout = .single; s.axis = .horizontal; s.flow = .leftToRight
        case .webtoon: s.layout = .continuous; s.axis = .vertical; s.pageGap = false
        }
        return s
    }

    public func matches(_ preset: ReaderPreset) -> Bool {
        let t = applying(preset)
        switch preset {
        case .webtoon: return layout == t.layout && axis == t.axis
        default: return layout == t.layout && axis == t.axis && flow == t.flow
        }
    }
}

/// Groups page indices into what is shown at once.
public enum SpreadBuilder {
    public static func spreads(pageCount: Int, layout: PageLayout, firstAlone: Bool) -> [[Int]] {
        guard pageCount > 0 else { return [] }
        guard layout == .double else { return (0..<pageCount).map { [$0] } }
        var out: [[Int]] = []
        var i = 0
        if firstAlone { out.append([0]); i = 1 }
        while i < pageCount {
            if i + 1 < pageCount { out.append([i, i + 1]); i += 2 } else { out.append([i]); i += 1 }
        }
        return out
    }

    public static func spreadIndex(containing page: Int, in spreads: [[Int]]) -> Int {
        spreads.firstIndex { $0.contains(page) } ?? 0
    }
}
