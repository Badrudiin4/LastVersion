import Foundation

/// How the panels of a page were found.
public enum PanelMode: String, Codable, Sendable {
    /// Straight strips of paper between panels (the common case).
    case gutters
    /// Panels found as separate shapes: diagonal, pinwheel and staggered layouts.
    case components
    /// Two pages side by side, each read in turn.
    case spread
    /// No panel layout: a splash page, a page of text, or a layout that could not be read.
    case wholePage
    /// Nothing on the page.
    case blank
}

/// What the detector found on one page, and how far to trust it.
public struct PanelAnalysis: Equatable, Codable, Sendable {
    /// In reading order, as fractions of the page. Empty for `wholePage` and `blank`.
    public var panels: [PanelRect]
    /// 0...1. Below `reliableThreshold` the panels are a guess and callers should fall back instead of using them.
    public var confidence: Double
    public var mode: PanelMode

    /// Confidence needed before the camera is sent to the panels found.
    public static let reliableThreshold = 0.65

    public init(panels: [PanelRect], confidence: Double, mode: PanelMode) {
        self.panels = panels; self.confidence = confidence; self.mode = mode
    }

    public var isReliable: Bool { confidence >= Self.reliableThreshold }

    /// True when there are panels the camera can visit.
    public var hasUsablePanels: Bool { isReliable && !panels.isEmpty }

    public var isBlank: Bool { mode == .blank }
}
