import AppKit
import CoreImage
import IOSurface

/// Grabs frames of the guest's screen for the Dock tile.
///
/// VZVirtualMachineView shows a framebuffer rendered in Virtualization's own
/// process, so in-process view caching comes back empty. We try, in order:
///   0. WindowServer's composite of our own window (no permission needed),
///   1. the framebuffer surface/image found in the view's layer tree,
///   2. AppKit view caching.
@MainActor
final class ScreenGrabber: NSObject {
    private weak var window: NSWindow?
    private weak var view: NSView?
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var method: String?

    func attach(to window: NSWindow, view: NSView) {
        self.window = window
        self.view = view
    }

    var latestFrame: CGImage? {
        guard let view else { return nil }
        if let dir = UserDefaults.standard.string(forKey: "TerrariumDebugCapture") { dump(view, to: dir) }
        // ScreenCaptureKit is the reliable path: it sees the composited guest
        // screen even when the window is covered. The in-process paths are a
        // fallback for when Screen Recording access hasn't been granted.
        if let img = fromWindowServer(), !img.isBlank { log("windowserver"); return img }
        if let img = fromLayers(view.layer), !img.isBlank { log("layer"); return img }
        if let img = fromCache(view), !img.isBlank { log("cache"); return img }
        return nil
    }

    /// `defaults write local.terrarium.Terrarium TerrariumDebugCapture /some/dir` dumps each strategy's output.
    private func dump(_ view: NSView, to dir: String) {
        func save(_ img: CGImage?, _ name: String) {
            guard let img, let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
                try? "none".write(toFile: "\(dir)/\(name).txt", atomically: true, encoding: .utf8); return
            }
            try? d.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        save(fromLayers(view.layer), "layer")
        save(fromCache(view), "cache")
        var tree = ""
        func walk(_ l: CALayer?, _ depth: Int) {
            guard let l else { return }
            var c = "-"
            if let contents = l.contents {
                c = String(describing: type(of: contents as AnyObject))
                if let sf = contents as? IOSurface {
                    let pf = sf.pixelFormat
                    let fourcc = String(bytes: [24, 16, 8, 0].map { UInt8((pf >> $0) & 0xff) }, encoding: .ascii) ?? "?"
                    c += " \(sf.width)x\(sf.height) fmt=\(fourcc) bpe=\(sf.bytesPerElement) planes=\(sf.planeCount)"
                }
            }
            tree += String(repeating: "  ", count: depth) + "\(type(of: l)) contents=\(c) frame=\(l.frame) hidden=\(l.isHidden)\n"
            for s in l.sublayers ?? [] { walk(s, depth + 1) }
        }
        func walkView(_ v: NSView, _ depth: Int) {
            tree += String(repeating: "  ", count: depth) + "VIEW \(type(of: v)) wantsLayer=\(v.wantsLayer)\n"
            walk(v.layer, depth + 1)
            for sv in v.subviews { walkView(sv, depth + 1) }
        }
        walkView(view, 0)
        try? tree.write(toFile: "\(dir)/tree.txt", atomically: true, encoding: .utf8)
    }

    private func log(_ m: String) {
        if method != m { NSLog("Terrarium: screen preview via \(m)"); method = m }
    }

    // 0. WindowServer: the composited contents of our own window. An app may
    // always capture its own windows, so this needs no Screen Recording access.
    // The function is hidden from the Swift SDK, so look it up at runtime.
    private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let createImage: CreateImageFn? = {
        guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let sym = dlsym(h, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(sym, to: CreateImageFn.self)
    }()

    private func fromWindowServer() -> CGImage? {
        guard let window, window.isVisible, window.windowNumber > 0, let fn = Self.createImage,
              let full = fn(.null, 1 << 3 /* includingWindow */, CGWindowID(window.windowNumber),
                            1 << 0 | 1 << 4 /* ignoreFraming | nominalResolution */)?.takeRetainedValue()
        else { return nil }
        // Crop away the title bar: keep only the content area.
        let scale = CGFloat(full.height) / max(window.frame.height, 1)
        let content = window.contentLayoutRect
        let top = (window.frame.height - content.maxY) * scale
        let crop = CGRect(x: content.minX * scale, y: top, width: content.width * scale, height: content.height * scale)
        return full.cropping(to: crop.integral) ?? full
    }

    // 1. Layer tree
    private func fromLayers(_ layer: CALayer?, depth: Int = 0) -> CGImage? {
        guard let layer, depth < 12 else { return nil }
        if let contents = layer.contents {
            let cf = contents as CFTypeRef
            if CFGetTypeID(cf) == IOSurfaceGetTypeID() {
                let surface = unsafeBitCast(cf, to: IOSurfaceRef.self)
                let image = CIImage(ioSurface: surface)
                if let cg = ci.createCGImage(image, from: image.extent) { return cg }
            } else if CFGetTypeID(cf) == CGImage.typeID {
                return (contents as! CGImage)
            }
        }
        for sub in layer.sublayers ?? [] {
            if let img = fromLayers(sub, depth: depth + 1) { return img }
        }
        return nil
    }

    // 2. AppKit caching
    private func fromCache(_ view: NSView) -> CGImage? {
        guard view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }
}
