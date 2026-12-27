import SwiftUI

/// A zoom and shift the reader asks for (Smart Panel moves the camera to a panel this way).
struct ZoomFocus: Equatable {
    var zoom: CGFloat
    var pan: CGSize
    var id = UUID()
}

/// Pinch to zoom, drag to look around, double-tap to zoom in and out. Wraps the reader's whole page area so it
/// works the same for paged, double-page and continuous reading.
///
/// While the pages are zoomed, drags pan the picture instead of turning the page (the reader switches its
/// scrolling off for that). Continuous vertical reading keeps scrolling by itself and only gains sideways panning.
struct PinchZoom: ViewModifier {
    @Binding var zoom: CGFloat
    let enabled: Bool
    let doubleTapZooms: Bool
    let maxZoom: CGFloat
    /// True for continuous vertical reading, where the scroll view already handles up and down.
    let verticalScrolls: Bool
    let size: CGSize
    /// Changing this puts the page back to 100% (new page, new chapter).
    let resetToken: Int
    /// When set, the page glides to this zoom and position, then the binding is cleared.
    @Binding var focus: ZoomFocus?

    @State private var baseZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var basePan: CGSize = .zero

    private var zoomedIn: Bool { zoom > 1.01 }

    func body(content: Content) -> some View {
        content
            .scaleEffect(zoom)
            .offset(pan)
            // `.subviews` switches only this gesture off and leaves the pages' own scrolling alone.
            .gesture(doubleTap, including: enabled && doubleTapZooms ? .all : .subviews)
            .simultaneousGesture(magnify, including: enabled ? .all : .subviews)
            .simultaneousGesture(drag, including: enabled && zoomedIn ? .all : .subviews)
            .onChange(of: resetToken) { _, _ in reset(animated: false) }
            .onChange(of: focus) { _, requested in
                guard let requested else { return }
                glide(to: requested)
                focus = nil
            }
            .onChange(of: enabled) { _, on in if !on { reset(animated: false) } }
    }

    // MARK: Gestures

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(max(baseZoom * value.magnification, 1), max(maxZoom, baseZoom))
                pan = clamped(pan)
            }
            .onEnded { _ in
                if zoom < 1.05 {
                    reset(animated: true)
                } else {
                    baseZoom = zoom
                    pan = clamped(pan)
                    basePan = pan
                }
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                let height = verticalScrolls ? 0 : basePan.height + value.translation.height
                pan = clamped(CGSize(width: basePan.width + value.translation.width, height: height))
            }
            .onEnded { _ in basePan = pan }
    }

    private var doubleTap: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { tap in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    if zoomedIn {
                        zoom = 1; baseZoom = 1; pan = .zero; basePan = .zero
                    } else {
                        let target = min(maxZoom, 2.5)
                        zoom = target; baseZoom = target
                        // Bring the tapped spot to the middle of the screen.
                        let dx = -(tap.location.x - size.width / 2) * target
                        let dy = verticalScrolls ? 0 : -(tap.location.y - size.height / 2) * target
                        pan = clamped(CGSize(width: dx, height: dy))
                        basePan = pan
                    }
                }
            }
    }

    // MARK: Helpers

    /// The picture may not be dragged past its own edges.
    private func clamped(_ value: CGSize, at level: CGFloat? = nil) -> CGSize {
        let level = level ?? zoom
        let maxX = max(0, (level - 1) * size.width / 2)
        let maxY = max(0, (level - 1) * size.height / 2)
        return CGSize(width: min(max(value.width, -maxX), maxX), height: min(max(value.height, -maxY), maxY))
    }

    private func glide(to target: ZoomFocus) {
        withAnimation(.smooth(duration: 0.45)) {
            zoom = max(1, target.zoom); baseZoom = zoom
            pan = clamped(verticalScrolls ? CGSize(width: target.pan.width, height: 0) : target.pan, at: zoom)
            basePan = pan
        }
    }

    private func reset(animated: Bool) {
        if animated {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { clear() }
        } else {
            clear()
        }
    }

    private func clear() {
        zoom = 1; baseZoom = 1; pan = .zero; basePan = .zero
    }
}
