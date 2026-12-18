import AppKit

/// Draws the live screen preview into this process's Dock tile, and stamps the
/// last frame onto the machine bundle's Finder icon.
@MainActor
final class DockPreview {
    private let tile = PreviewTileView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
    private var timer: Timer?
    private var lastFinderStamp = Date.distantPast
    /// Only frames captured in this run are written back to the bundle.
    private var hasFreshFrame = false
    private weak var session: MachineSession?

    init(session: MachineSession) {
        self.session = session
        tile.kind = session.bundle.config.kind
        tile.brand = DistroBrand.of(session.bundle.config)
        // Start from the last frame we saw, so the tile isn't blank while booting.
        if let img = NSImage(contentsOf: session.bundle.previewURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
           !img.isBlank {
            tile.image = img
        }
        NSApp.dockTile.contentView = tile
        NSApp.dockTile.display()
    }

    func start(interval: TimeInterval = 1.0) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func stop() { timer?.invalidate(); timer = nil }

    func setState(_ state: SessionState) {
        tile.state = state
        NSApp.dockTile.display()
    }

    func refresh() {
        guard let session else { return }
        if let img = session.snapshot(), !img.isBlank {
            tile.image = img
            hasFreshFrame = true
            if Date().timeIntervalSince(lastFinderStamp) > 30 { stampFinderIcon() }
        }
        tile.state = session.state
        NSApp.dockTile.display()
    }

    /// Writes preview.png and makes the bundle's Finder icon show the screen.
    func stampFinderIcon() {
        guard let session else { return }
        // The Quick Look card follows every stamp: settings, suspension, last frame.
        defer { QuickLookCard.write(for: session.bundle, screen: hasFreshFrame ? tile.image : nil) }
        guard hasFreshFrame, let img = tile.image else { return }
        lastFinderStamp = Date()
        let rep = NSBitmapImageRep(cgImage: img)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: session.bundle.previewURL)
        }
        let icon = PreviewTileView.render(image: img, kind: session.bundle.config.kind, brand: DistroBrand.of(session.bundle.config),
                                          state: nil, size: 512)
        NSWorkspace.shared.setIcon(icon, forFile: session.bundle.url.path, options: [])
    }
}

final class PreviewTileView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var state: SessionState = .preparing { didSet { needsDisplay = true } }
    var kind: MachineKind = .linux
    var brand: DistroBrand?

    override func draw(_ dirtyRect: NSRect) {
        PreviewTileView.draw(image: image, kind: kind, brand: brand, state: state, in: bounds)
    }

    static func render(image: CGImage?, kind: MachineKind, brand: DistroBrand? = nil, state: SessionState?, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(image: image, kind: kind, brand: brand, state: state, in: rect)
            return true
        }
    }

    /// A small display: dark bezel, the guest's screen, a status light.
    static func draw(image: CGImage?, kind: MachineKind, brand: DistroBrand? = nil, state: SessionState?, in rect: NSRect) {
        let s = rect.width
        let aspect: CGFloat = image.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) } ?? 1.6
        var w = s * 0.94, h = w / aspect
        if h > s * 0.80 { h = s * 0.80; w = h * aspect }
        let screenRect = NSRect(x: (s - w) / 2, y: (s - h) / 2 + s * 0.03, width: w, height: h)

        // Bezel with soft shadow
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = s * 0.03
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.set()
        let bezelRect = screenRect.insetBy(dx: -s * 0.025, dy: -s * 0.025)
        let bezel = NSBezierPath(roundedRect: bezelRect, xRadius: s * 0.06, yRadius: s * 0.06)
        NSColor(white: 0.10, alpha: 1).setFill()
        bezel.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Screen
        let screen = NSBezierPath(roundedRect: screenRect, xRadius: s * 0.035, yRadius: s * 0.035)
        NSGraphicsContext.saveGraphicsState()
        screen.addClip()
        if let image, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .high
            ctx.draw(image, in: screenRect)
            if state == .stopped || state == .paused {
                NSColor.black.withAlphaComponent(0.45).setFill()
                screenRect.fill()
            }
        } else if let brand, let logo = brand.logoImage {
            // No picture yet: the distribution's logo on its color.
            let c = brand.color
            NSGradient(starting: c.blended(withFraction: 0.15, of: .white) ?? c,
                       ending: c.blended(withFraction: 0.35, of: .black) ?? c)?.draw(in: screenRect, angle: -90)
            let side = h * 0.58
            let r = NSRect(x: screenRect.midX - side / 2, y: screenRect.midY - side / 2, width: side, height: side)
            let white = NSImage(size: r.size, flipped: false) { b in
                logo.draw(in: b); NSColor.white.set(); b.fill(using: .sourceAtop); return true
            }
            white.draw(in: r)
        } else {
            NSGradient(starting: NSColor(calibratedRed: 0.16, green: 0.20, blue: 0.30, alpha: 1),
                       ending: NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.10, alpha: 1))?
                .draw(in: screenRect, angle: -90)
            let symbol: String
            switch kind {
            case .macOS: symbol = "apple.logo"
            case .linux: symbol = "terminal"
            case .container: symbol = "shippingbox"
            }
            if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: h * 0.4, weight: .regular)
                    .applying(.init(paletteColors: [.white.withAlphaComponent(0.85)]))) {
                let sz = sym.size
                sym.draw(in: NSRect(x: screenRect.midX - sz.width / 2, y: screenRect.midY - sz.height / 2,
                                    width: sz.width, height: sz.height))
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        // Status light, bottom-right of the bezel
        guard let state else { return }
        let color: NSColor
        switch state {
        case .running: color = .systemGreen
        case .preparing, .stopping: color = .systemOrange
        case .paused: color = .systemYellow
        case .stopped: color = .systemGray
        }
        let d = s * 0.16
        let dot = NSRect(x: bezelRect.maxX - d * 0.8, y: bezelRect.minY - d * 0.2, width: d, height: d)
        NSColor(white: 0.1, alpha: 1).setFill()
        NSBezierPath(ovalIn: dot.insetBy(dx: -s * 0.015, dy: -s * 0.015)).fill()
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
    }
}

extension CGImage {
    /// True when the frame is (nearly) one flat colour: before the guest draws
    /// anything, or when a capture path hands back an empty surface.
    var isBlank: Bool {
        let w = 16, h = 16
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.interpolationQuality = .none
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return false }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var lo: [UInt8] = [255, 255, 255], hi: [UInt8] = [0, 0, 0]
        for i in 0..<(w * h) {
            for c in 0..<3 { lo[c] = min(lo[c], p[i * 4 + c]); hi[c] = max(hi[c], p[i * 4 + c]) }
        }
        return (0..<3).allSatisfy { hi[$0] - lo[$0] < 12 }
    }
}
