import Foundation

/// Where the reader was in a chapter, saved so reading resumes on the same panel.
public struct SmartPosition: Codable, Equatable, Sendable {
    public var page: Int
    /// nil: the whole page was showing.
    public var panel: Int?
    /// The reading direction when this was saved. Panel numbers only mean the same thing in the same direction.
    public var rightToLeft: Bool
    /// The last tap went backwards.
    public var movedBackward: Bool

    public init(page: Int, panel: Int?, rightToLeft: Bool, movedBackward: Bool = false) {
        self.page = page; self.panel = panel; self.rightToLeft = rightToLeft; self.movedBackward = movedBackward
    }

    /// The panel to resume on, or nil if only the page should be restored: the reading direction changed
    /// since saving, so panel numbers no longer line up.
    public func panelToResume(rightToLeft current: Bool) -> Int? {
        rightToLeft == current ? panel : nil
    }
}

/// Boxes the person set for a page by hand (drawn, resized, deleted, re-ordered). They replace detection for
/// that page.
public struct PanelOverride: Codable, Equatable, Sendable {
    public var page: Int
    public var panels: [PanelRect]

    public init(page: Int, panels: [PanelRect]) {
        self.page = page; self.panels = panels
    }
}
