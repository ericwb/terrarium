// Draws the installer window's background: assets/dmg/background.tiff, holding
// 1x and 2x (Retina) versions. Layout matches scripts/dmg-settings.py:
// a 640×400 window, Terrarium.app centered at (170, 190), Applications at (470, 190).
// Usage: swift scripts/make-dmg-background.swift
import AppKit

let W: CGFloat = 640, H: CGFloat = 400

func render(scale: CGFloat, to path: String) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)   // points, so the 2x file is marked 144 dpi
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // Drawing is flipped to Finder's coordinates: y grows downward.
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: -1)

    NSGradient(starting: NSColor(white: 0.985, alpha: 1), ending: NSColor(white: 0.92, alpha: 1))!
        .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 90)

    // Arrow between the two icons (icons are 128 pt, centered at y = 190).
    let y: CGFloat = 190, x0: CGFloat = 262, x1: CGFloat = 378
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: x0, y: y)); arrow.line(to: NSPoint(x: x1 - 6, y: y))
    arrow.lineWidth = 5; arrow.lineCapStyle = .round
    NSColor(white: 0.62, alpha: 1).setStroke(); arrow.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: x1 - 20, y: y - 15)); head.line(to: NSPoint(x: x1, y: y)); head.line(to: NSPoint(x: x1 - 20, y: y + 15))
    head.lineWidth = 5; head.lineCapStyle = .round; head.lineJoinStyle = .round; head.stroke()

    // Hint under the icons and their labels.
    let style = NSMutableParagraphStyle(); style.alignment = .center
    let hint = NSAttributedString(string: "Drag Terrarium to Applications to install", attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .regular),
        .foregroundColor: NSColor(white: 0.45, alpha: 1), .paragraphStyle: style])
    NSGraphicsContext.saveGraphicsState()
    ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: -1)   // text draws unflipped
    hint.draw(in: NSRect(x: 0, y: H - 318, width: W, height: 20))
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("terrarium-dmg-bg")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
try render(scale: 1, to: tmp.appendingPathComponent("background.png").path)
try render(scale: 2, to: tmp.appendingPathComponent("background@2x.png").path)
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
p.arguments = ["-cathidpicheck", tmp.appendingPathComponent("background.png").path,
               tmp.appendingPathComponent("background@2x.png").path, "-out", "assets/dmg/background.tiff"]
try p.run(); p.waitUntilExit()
guard p.terminationStatus == 0 else { fatalError("tiffutil failed") }
print("wrote assets/dmg/background.tiff")
