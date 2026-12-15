// Renders Terrarium's app and document icons into Resources/*.icns.
// Usage: swift scripts/make-icons.swift
import AppKit

func png(_ size: Int, _ draw: (CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func symbol(_ name: String, _ pt: CGFloat, _ color: NSColor, at c: NSPoint) {
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: pt, weight: .medium).applying(.init(paletteColors: [color]))) else { return }
    let s = img.size
    img.draw(in: NSRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height))
}

/// App icon: a glass terrarium holding a sprout and a glowing little screen.
func appIcon(_ s: CGFloat) {
    let r = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let tile = NSBezierPath(roundedRect: r, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = s * 0.03; sh.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    sh.shadowColor = .black.withAlphaComponent(0.35); sh.set()
    NSColor.black.setFill(); tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(calibratedRed: 0.13, green: 0.30, blue: 0.27, alpha: 1),
                        NSColor(calibratedRed: 0.05, green: 0.13, blue: 0.14, alpha: 1)])!.draw(in: tile, angle: -90)

    // Glass case
    let glass = NSRect(x: s * 0.22, y: s * 0.2, width: s * 0.56, height: s * 0.6)
    let case_ = NSBezierPath(roundedRect: glass, xRadius: s * 0.07, yRadius: s * 0.07)
    NSColor.white.withAlphaComponent(0.10).setFill(); case_.fill()

    NSGraphicsContext.saveGraphicsState()
    case_.addClip()
    // Soil
    let soil = NSRect(x: glass.minX, y: glass.minY, width: glass.width, height: glass.height * 0.24)
    NSGradient(colors: [NSColor(calibratedRed: 0.42, green: 0.29, blue: 0.18, alpha: 1),
                        NSColor(calibratedRed: 0.25, green: 0.16, blue: 0.10, alpha: 1)])!.draw(in: soil, angle: -90)
    NSColor(calibratedRed: 0.30, green: 0.62, blue: 0.30, alpha: 1).setFill()
    NSRect(x: soil.minX, y: soil.maxY - s * 0.02, width: soil.width, height: s * 0.02).fill()
    // Sprout on the left
    symbol("leaf.fill", s * 0.13, NSColor(calibratedRed: 0.45, green: 0.85, blue: 0.45, alpha: 1),
           at: NSPoint(x: glass.minX + glass.width * 0.25, y: soil.maxY + s * 0.075))
    // Little screen standing in the soil on the right
    let screen = NSRect(x: glass.minX + glass.width * 0.46, y: soil.maxY + s * 0.03, width: glass.width * 0.42, height: s * 0.2)
    NSColor(white: 0.08, alpha: 1).setFill()
    NSBezierPath(roundedRect: screen.insetBy(dx: -s * 0.012, dy: -s * 0.012), xRadius: s * 0.025, yRadius: s * 0.025).fill()
    NSGradient(colors: [NSColor(calibratedRed: 0.35, green: 0.85, blue: 0.95, alpha: 1),
                        NSColor(calibratedRed: 0.20, green: 0.50, blue: 0.95, alpha: 1)])!
        .draw(in: NSBezierPath(roundedRect: screen, xRadius: s * 0.018, yRadius: s * 0.018), angle: -90)
    symbol("chevron.right", s * 0.05, .white.withAlphaComponent(0.95), at: NSPoint(x: screen.minX + s * 0.045, y: screen.midY))
    NSColor.white.withAlphaComponent(0.95).setFill()
    NSRect(x: screen.minX + s * 0.075, y: screen.midY - s * 0.009, width: s * 0.06, height: s * 0.018).fill()
    // Glass highlight
    NSColor.white.withAlphaComponent(0.18).setFill()
    NSBezierPath(roundedRect: NSRect(x: glass.minX + s * 0.035, y: glass.minY + glass.height * 0.32,
                                     width: s * 0.03, height: glass.height * 0.55), xRadius: s * 0.015, yRadius: s * 0.015).fill()
    NSGraphicsContext.restoreGraphicsState()

    // Rim and lid
    NSColor.white.withAlphaComponent(0.55).setStroke()
    case_.lineWidth = s * 0.012; case_.stroke()
    NSColor(white: 0.85, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: glass.minX - s * 0.02, y: glass.maxY - s * 0.01, width: glass.width + s * 0.04, height: s * 0.045),
                 xRadius: s * 0.02, yRadius: s * 0.02).fill()
}

/// Document icons: a small display showing the machine kind.
func docIcon(_ s: CGFloat, _ sym: String) {
    let screen = NSRect(x: s * 0.1, y: s * 0.24, width: s * 0.8, height: s * 0.52)
    let bezel = screen.insetBy(dx: -s * 0.025, dy: -s * 0.025)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = s * 0.03; sh.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    sh.shadowColor = .black.withAlphaComponent(0.45); sh.set()
    NSColor(white: 0.1, alpha: 1).setFill()
    NSBezierPath(roundedRect: bezel, xRadius: s * 0.06, yRadius: s * 0.06).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(calibratedRed: 0.16, green: 0.20, blue: 0.30, alpha: 1),
               ending: NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.10, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: screen, xRadius: s * 0.035, yRadius: s * 0.035), angle: -90)
    symbol(sym, s * 0.2, .white.withAlphaComponent(0.85), at: NSPoint(x: screen.midX, y: screen.midY))
}

func icns(_ name: String, _ draw: @escaping (CGFloat) -> Void) throws {
    let dir = URL(fileURLWithPath: "build/\(name).iconset")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try png(base, draw).write(to: dir.appendingPathComponent("icon_\(base)x\(base).png"))
        try png(base * 2, draw).write(to: dir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", dir.path, "-o", "Resources/\(name).icns"]
    try p.run(); p.waitUntilExit()
}

try icns("Terrarium", appIcon)
try icns("TerrariumVM") { docIcon($0, "desktopcomputer") }
try icns("TerrariumContainer") { docIcon($0, "shippingbox") }
print("icons written to Resources/")
