// Renders Terrarium's app and document icons into Resources/*.icns, and the
// app icon into docs/icon.png for the README.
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

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// Apple's icon grid: an 824/1024 squircle-ish tile, centred, with a soft shadow.
func tile(_ s: CGFloat, _ top: NSColor, _ bottom: NSColor) -> NSBezierPath {
    let r = NSRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let p = NSBezierPath(roundedRect: r, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = s * 0.025; sh.shadowOffset = NSSize(width: 0, height: -s * 0.01)
    sh.shadowColor = .black.withAlphaComponent(0.3); sh.set()
    bottom.setFill(); p.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: top, ending: bottom)!.draw(in: p, angle: -90)
    return p
}

/// A leaf from `base` towards `tip`, `width` across at its widest.
func leaf(_ base: NSPoint, _ tip: NSPoint, _ width: CGFloat, _ light: NSColor, _ dark: NSColor, vein: NSColor? = nil) {
    let dx = tip.x - base.x, dy = tip.y - base.y
    let len = hypot(dx, dy), nx = -dy / len, ny = dx / len
    func pt(_ t: CGFloat, _ side: CGFloat) -> NSPoint {
        NSPoint(x: base.x + dx * t + nx * side, y: base.y + dy * t + ny * side)
    }
    let p = NSBezierPath()
    p.move(to: base)
    p.curve(to: tip, controlPoint1: pt(0.25, width * 0.75), controlPoint2: pt(0.75, width * 0.6))
    p.curve(to: base, controlPoint1: pt(0.75, -width * 0.6), controlPoint2: pt(0.25, -width * 0.75))
    p.close()
    NSGradient(starting: light, ending: dark)!.draw(in: p, angle: atan2(dy, dx) * 180 / .pi + 90)
    if let vein {
        vein.setStroke()
        let v = NSBezierPath(); v.move(to: pt(0.06, 0)); v.curve(to: pt(0.86, 0), controlPoint1: pt(0.35, width * 0.06), controlPoint2: pt(0.6, width * 0.04))
        v.lineWidth = width * 0.07; v.lineCapStyle = .round; v.stroke()
    }
}

func stem(_ from: NSPoint, _ to: NSPoint, bend: CGFloat, width: CGFloat, color: NSColor) {
    let p = NSBezierPath(); p.move(to: from)
    p.curve(to: to, controlPoint1: NSPoint(x: from.x + bend, y: from.y + (to.y - from.y) * 0.4),
            controlPoint2: NSPoint(x: to.x + bend * 0.3, y: to.y - (to.y - from.y) * 0.3))
    p.lineWidth = width; p.lineCapStyle = .round; color.setStroke(); p.stroke()
}

/// App icon: a glass cloche over a sprout on a wooden base, on a pale sage tile.
func appIcon(_ s: CGFloat) {
    _ = tile(s, rgb(232, 240, 226), rgb(196, 214, 188))
    let cx = s / 2
    // wooden base
    let base = NSRect(x: cx - s * 0.27, y: s * 0.2, width: s * 0.54, height: s * 0.075)
    NSGradient(starting: rgb(176, 120, 76), ending: rgb(118, 74, 44))!.draw(in: NSBezierPath(roundedRect: base, xRadius: s * 0.03, yRadius: s * 0.03), angle: -90)
    // soil + plant
    let soilTop = base.maxY + s * 0.04
    rgb(92, 64, 44).setFill()
    let mound = NSBezierPath(); mound.move(to: NSPoint(x: cx - s * 0.2, y: base.maxY))
    mound.curve(to: NSPoint(x: cx + s * 0.2, y: base.maxY), controlPoint1: NSPoint(x: cx - s * 0.12, y: soilTop + s * 0.02), controlPoint2: NSPoint(x: cx + s * 0.12, y: soilTop + s * 0.02))
    mound.close(); mound.fill()
    let g = rgb(46, 140, 72)
    stem(NSPoint(x: cx, y: soilTop - s * 0.01), NSPoint(x: cx, y: s * 0.52), bend: s * 0.02, width: s * 0.018, color: g)
    leaf(NSPoint(x: cx, y: s * 0.42), NSPoint(x: cx - s * 0.15, y: s * 0.5), s * 0.07, rgb(120, 205, 110), rgb(40, 130, 70), vein: .white.withAlphaComponent(0.35))
    leaf(NSPoint(x: cx, y: s * 0.48), NSPoint(x: cx + s * 0.15, y: s * 0.6), s * 0.075, rgb(130, 215, 120), rgb(40, 135, 72), vein: .white.withAlphaComponent(0.35))
    leaf(NSPoint(x: cx, y: s * 0.52), NSPoint(x: cx - s * 0.04, y: s * 0.66), s * 0.045, rgb(150, 225, 130), rgb(60, 150, 80))
    // glass dome
    let dome = NSBezierPath()
    let l = cx - s * 0.235, rr = cx + s * 0.235, bottom = base.maxY - s * 0.005, shoulder = s * 0.5
    dome.move(to: NSPoint(x: l, y: bottom)); dome.line(to: NSPoint(x: l, y: shoulder))
    dome.curve(to: NSPoint(x: rr, y: shoulder), controlPoint1: NSPoint(x: l, y: s * 0.79), controlPoint2: NSPoint(x: rr, y: s * 0.79))
    dome.line(to: NSPoint(x: rr, y: bottom)); dome.close()
    NSGradient(colors: [.white.withAlphaComponent(0.32), .white.withAlphaComponent(0.08)])!.draw(in: dome, angle: 0)
    NSColor.white.withAlphaComponent(0.85).setStroke(); dome.lineWidth = s * 0.012; dome.stroke()
    // knob
    rgb(250, 252, 250).setFill()
    NSBezierPath(ovalIn: NSRect(x: cx - s * 0.035, y: s * 0.715, width: s * 0.07, height: s * 0.07)).fill()
    // highlight
    let hl = NSBezierPath(); hl.move(to: NSPoint(x: l + s * 0.045, y: s * 0.33)); hl.line(to: NSPoint(x: l + s * 0.045, y: s * 0.52))
    hl.curve(to: NSPoint(x: cx - s * 0.08, y: s * 0.715), controlPoint1: NSPoint(x: l + s * 0.045, y: s * 0.64), controlPoint2: NSPoint(x: cx - s * 0.14, y: s * 0.7))
    hl.lineWidth = s * 0.022; hl.lineCapStyle = .round; NSColor.white.withAlphaComponent(0.6).setStroke(); hl.stroke()
}


/// Document icons, matching the app icon: a sage tile with a glass-dome outline
/// around the machine kind's symbol.
func docIcon(_ s: CGFloat, _ sym: String) {
    _ = tile(s, rgb(232, 240, 226), rgb(196, 214, 188))
    let cx = s / 2
    let base = NSRect(x: cx - s * 0.27, y: s * 0.2, width: s * 0.54, height: s * 0.06)
    NSGradient(starting: rgb(176, 120, 76), ending: rgb(118, 74, 44))!.draw(in: NSBezierPath(roundedRect: base, xRadius: s * 0.03, yRadius: s * 0.03), angle: -90)
    symbol(sym, s * 0.2, rgb(40, 120, 70), at: NSPoint(x: cx, y: s * 0.42))
    let dome = NSBezierPath()
    let l = cx - s * 0.235, rr = cx + s * 0.235, bottom = base.maxY, shoulder = s * 0.5
    dome.move(to: NSPoint(x: l, y: bottom)); dome.line(to: NSPoint(x: l, y: shoulder))
    dome.curve(to: NSPoint(x: rr, y: shoulder), controlPoint1: NSPoint(x: l, y: s * 0.79), controlPoint2: NSPoint(x: rr, y: s * 0.79))
    dome.line(to: NSPoint(x: rr, y: bottom))
    NSColor.white.withAlphaComponent(0.9).setStroke(); dome.lineWidth = s * 0.014; dome.stroke()
    rgb(250, 252, 250).setFill()
    NSBezierPath(ovalIn: NSRect(x: cx - s * 0.035, y: s * 0.715, width: s * 0.07, height: s * 0.07)).fill()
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
// The README shows the app icon too.
try FileManager.default.createDirectory(at: URL(fileURLWithPath: "docs"), withIntermediateDirectories: true)
try png(512, appIcon).write(to: URL(fileURLWithPath: "docs/icon.png"))
try icns("TerrariumVM") { docIcon($0, "desktopcomputer") }
try icns("TerrariumContainer") { docIcon($0, "shippingbox") }
print("icons written to Resources/")
