import AppKit
import Testing
@testable import Terrarium

@Suite struct WindowPlacementTests {
    /// The window used to be centered before it had a size, then grew under the Dock.
    @Test @MainActor func newMachineWindowOpensOnScreen() async throws {
        _ = NSApplication.shared
        let controller = NewMachineWindowController(onCreated: { _ in }, onCancel: {})
        let window = try #require(controller.window)
        controller.showWindow(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }   // no display
        #expect(window.frame.height > 400)
        #expect(window.frame.maxY <= visible.maxY)
        if window.frame.height <= visible.height { #expect(window.frame.minY >= visible.minY) }
        #expect(abs(window.frame.midX - visible.midX) <= 1)
    }

    @Test func staysAboveTheDock() {
        let visible = NSRect(x: 0, y: 80, width: 1470, height: 840)
        func origin(_ x: CGFloat, _ y: CGFloat, height: CGFloat) -> NSPoint {
            NSWindow.origin(for: NSRect(x: x, y: y, width: 760, height: height), in: visible)
        }
        #expect(origin(300, 200, height: 500) == NSPoint(x: 300, y: 200))   // fits: stays put
        #expect(origin(300, 40, height: 800) == NSPoint(x: 300, y: 80))     // under the Dock: moves up
        #expect(origin(1200, 200, height: 500) == NSPoint(x: 710, y: 200))  // off the side: moves in
        #expect(origin(300, 0, height: 1000) == NSPoint(x: 300, y: -80))    // too tall: title bar stays on screen
    }
}
