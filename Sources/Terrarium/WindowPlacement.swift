import AppKit

extension NSWindow {
    /// Sizes the window to its content, then centers it. A SwiftUI form has no
    /// size until it's laid out, so centering first puts the window off to the
    /// side, and then it grows down under the Dock.
    func fitContentAndCenter() {
        layoutIfNeeded()
        if let fitting = contentViewController?.view.fittingSize, fitting.height > 0 { setContentSize(fitting) }
        center()
        keepOnScreen()
    }

    /// Moves the window up or sideways if part of it is off screen or under the
    /// Dock. If it's too tall to fit, the title bar stays reachable.
    func keepOnScreen() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let origin = Self.origin(for: frame, in: visible)
        if origin != frame.origin { setFrameOrigin(origin) }
    }

    static func origin(for frame: NSRect, in visible: NSRect) -> NSPoint {
        NSPoint(x: max(visible.minX, min(frame.minX, visible.maxX - frame.width)),
                y: min(max(frame.minY, visible.minY), visible.maxY - frame.height))
    }
}
