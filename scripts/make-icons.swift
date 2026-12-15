// Renders Burrow's app and document icons into Resources/*.icns.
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

/// App icon: a squircle "burrow" opening with a glowing display inside.
func appIcon(_ s: CGFloat) {
    let r = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let path = NSBezierPath(roundedRect: r, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = s * 0.03; sh.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    sh.shadowColor = .black.withAlphaComponent(0.35); sh.set()
    NSColor.black.setFill(); path.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(calibratedRed: 0.36, green: 0.27, blue: 0.20, alpha: 1),
                        NSColor(calibratedRed: 0.17, green: 0.12, blue: 0.09, alpha: 1)])!.draw(in: path, angle: -90)
    // Tunnel mouth
    let mouth = NSBezierPath(ovalIn: NSRect(x: s * 0.2, y: s * 0.2, width: s * 0.6, height: s * 0.5))
    NSGradient(colors: [NSColor(white: 0.02, alpha: 1), NSColor(white: 0.12, alpha: 1)])!.draw(in: mouth, relativeCenterPosition: .zero)
    // Display inside
    let screen = NSRect(x: s * 0.33, y: s * 0.35, width: s * 0.34, height: s * 0.22)
    NSColor(white: 0.08, alpha: 1).setFill()
    NSBezierPath(roundedRect: screen.insetBy(dx: -s * 0.015, dy: -s * 0.015), xRadius: s * 0.03, yRadius: s * 0.03).fill()
    NSGradient(colors: [NSColor(calibratedRed: 0.35, green: 0.80, blue: 0.95, alpha: 1),
                        NSColor(calibratedRed: 0.20, green: 0.45, blue: 0.95, alpha: 1)])!
        .draw(in: NSBezierPath(roundedRect: screen, xRadius: s * 0.02, yRadius: s * 0.02), angle: -90)
    symbol("chevron.right", s * 0.07, .white.withAlphaComponent(0.9), at: NSPoint(x: screen.minX + s * 0.07, y: screen.midY))
    NSColor.white.withAlphaComponent(0.9).setFill()
    NSRect(x: screen.minX + s * 0.11, y: screen.midY - s * 0.012, width: s * 0.08, height: s * 0.024).fill()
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

try icns("Burrow", appIcon)
try icns("BurrowVM") { docIcon($0, "desktopcomputer") }
try icns("BurrowContainer") { docIcon($0, "shippingbox") }
print("icons written to Resources/")
