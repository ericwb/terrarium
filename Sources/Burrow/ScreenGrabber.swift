import AppKit
import CoreImage
import IOSurface
import ScreenCaptureKit

/// Grabs frames of the guest's screen for the Dock tile.
///
/// VZVirtualMachineView composites the guest framebuffer itself, so ordinary
/// view caching may come back empty. We try, in order:
///   1. the framebuffer surface/image found in the view's layer tree,
///   2. AppKit view caching,
///   3. ScreenCaptureKit on our own window (needs Screen Recording access).
@MainActor
final class ScreenGrabber: NSObject {
    private weak var window: NSWindow?
    private weak var view: NSView?
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var stream: SCStream?
    private var streamFrame: CGImage?
    private var method: String?
    private let output = StreamOutput()

    func attach(to window: NSWindow, view: NSView) {
        self.window = window
        self.view = view
        output.onFrame = { [weak self] img in self?.streamFrame = img }
    }

    var latestFrame: CGImage? {
        guard let view else { return nil }
        if let dir = UserDefaults.standard.string(forKey: "BurrowDebugCapture") { dump(view, to: dir) }
        // ScreenCaptureKit is the reliable path: it sees the composited guest
        // screen even when the window is covered. The in-process paths are a
        // fallback for when Screen Recording access hasn't been granted.
        startStreamIfAllowed()
        if let img = streamFrame, !img.isBlank { log("screencapturekit"); return img }
        if let img = fromLayers(view.layer), !img.isBlank { log("layer"); return img }
        if let img = fromCache(view), !img.isBlank { log("cache"); return img }
        return nil
    }

    /// `defaults write local.burrow.Burrow BurrowDebugCapture /some/dir` dumps each strategy's output.
    private func dump(_ view: NSView, to dir: String) {
        func save(_ img: CGImage?, _ name: String) {
            guard let img, let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
                try? "none".write(toFile: "\(dir)/\(name).txt", atomically: true, encoding: .utf8); return
            }
            try? d.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        save(fromLayers(view.layer), "layer")
        save(fromCache(view), "cache")
        save(streamFrame, "stream")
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
        if method != m { NSLog("Burrow: screen preview via \(m)"); method = m }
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

    // 3. ScreenCaptureKit, streaming our own window at a low frame rate.
    private var streamStarting = false
    private func startStreamIfAllowed() {
        guard stream == nil, !streamStarting, let window else { return }
        guard CGPreflightScreenCaptureAccess() || UserDefaults.standard.bool(forKey: "askedScreenCapture") == false
        else { return }
        streamStarting = true
        UserDefaults.standard.set(true, forKey: "askedScreenCapture")
        let windowID = CGWindowID(window.windowNumber)
        Task {
            defer { streamStarting = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else { return }
                let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                let cfg = SCStreamConfiguration()
                cfg.width = 512
                cfg.height = Int(512 * window.frame.height / max(window.frame.width, 1))
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 2)
                cfg.showsCursor = false
                cfg.ignoreShadowsSingleWindow = true
                let s = SCStream(filter: filter, configuration: cfg, delegate: nil)
                try s.addStreamOutput(output, type: .screen, sampleHandlerQueue: .main)
                try await s.startCapture()
                stream = s
            } catch {
                NSLog("Burrow: ScreenCaptureKit unavailable: \(error.localizedDescription)")
            }
        }
    }
}

private final class StreamOutput: NSObject, SCStreamOutput {
    var onFrame: ((CGImage) -> Void)?
    private let ci = CIContext()

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pb = sb.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pb)
        guard let cg = ci.createCGImage(image, from: image.extent) else { return }
        MainActor.assumeIsolated { onFrame?(cg) }
    }
}
