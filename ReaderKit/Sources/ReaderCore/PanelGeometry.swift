import Foundation

/// How to zoom and move a page so a panel fills the screen: a zoom factor, and the sideways and up/down
/// shift to apply to the page after zooming it about the screen's centre.
public struct PanelFraming: Equatable, Sendable {
    public var zoom: Double
    public var panX: Double
    public var panY: Double

    public init(zoom: Double, panX: Double, panY: Double) {
        self.zoom = zoom; self.panX = panX; self.panY = panY
    }

    /// The whole page, as it is shown before any zooming.
    public static let wholePage = PanelFraming(zoom: 1, panX: 0, panY: 0)
}

public enum PanelGeometry {
    /// - Parameters:
    ///   - aspect: the page image's width divided by its height. The page is shown aspect-fit and centred.
    ///   - padding: breathing room around the panel, as a share of the panel's size on each side.
    ///   - maxZoom: panels are never zoomed further than this.
    public static func framing(for panel: PanelRect, aspect: Double, viewWidth: Double, viewHeight: Double,
                               padding: Double = 0.04, maxZoom: Double = 8) -> PanelFraming {
        guard aspect > 0, viewWidth > 0, viewHeight > 0 else { return .wholePage }

        // Where the page sits on screen.
        let imageWidth: Double, imageHeight: Double
        if aspect > viewWidth / viewHeight {
            imageWidth = viewWidth; imageHeight = viewWidth / aspect
        } else {
            imageHeight = viewHeight; imageWidth = viewHeight * aspect
        }
        let originX = (viewWidth - imageWidth) / 2
        let originY = (viewHeight - imageHeight) / 2

        let panelWidth = panel.width * imageWidth * (1 + 2 * padding)
        let panelHeight = panel.height * imageHeight * (1 + 2 * padding)
        guard panelWidth > 0, panelHeight > 0 else { return .wholePage }
        let fit = min(viewWidth / panelWidth, viewHeight / panelHeight)
        // A panel that is nearly the whole page needs no zoom.
        guard fit > 1.08 else { return .wholePage }
        let zoom = min(fit, maxZoom)

        // Zooming is about the screen's centre, so moving the panel's centre there takes a shift of
        // (screen centre - panel centre) times the zoom.
        let centreX = originX + panel.midX * imageWidth
        let centreY = originY + panel.midY * imageHeight
        return PanelFraming(zoom: zoom, panX: -(centreX - viewWidth / 2) * zoom, panY: -(centreY - viewHeight / 2) * zoom)
    }
}
