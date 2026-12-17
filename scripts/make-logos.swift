// Renders assets/logos/*.svg into Resources/Logos/*.png: 512 px, black on
// transparent, used by the app as template images (tinted when drawn).
// Usage: swift scripts/make-logos.swift
import AppKit

let src = URL(fileURLWithPath: "assets/logos"), dst = URL(fileURLWithPath: "Resources/Logos")
try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
let size = 512
for file in try FileManager.default.contentsOfDirectory(atPath: src.path) where file.hasSuffix(".svg") {
    guard let svg = NSImage(contentsOf: src.appendingPathComponent(file)) else { print("skipped \(file)"); continue }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let r = NSRect(x: 0, y: 0, width: size, height: size)
    svg.draw(in: r)
    NSColor.black.set(); r.fill(using: .sourceAtop)
    NSGraphicsContext.restoreGraphicsState()
    let name = (file as NSString).deletingPathExtension + ".png"
    try rep.representation(using: .png, properties: [:])!.write(to: dst.appendingPathComponent(name))
}
print("logos written to Resources/Logos/")
