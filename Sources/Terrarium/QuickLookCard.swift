import AppKit
import SwiftUI

/// The picture Finder's Quick Look (Space) shows for a machine: its last screen
/// and a summary of its settings. Quick Look reads QuickLook/Preview.png inside
/// a document package by itself, so no Quick Look extension is needed.
enum QuickLookCard {
    static let width: CGFloat = 640

    /// Rewrites `bundle`'s preview. `screen` is the latest frame, if one is at hand;
    /// otherwise the saved preview.png, or the placeholder tile, is shown.
    @MainActor
    static func write(for bundle: MachineBundle, screen: CGImage? = nil) {
        let c = bundle.config
        let image: NSImage
        if let screen {
            image = NSImage(cgImage: screen, size: NSSize(width: screen.width, height: screen.height))
        } else if let saved = NSImage(contentsOf: bundle.previewURL) {
            image = saved
        } else {
            image = PreviewTileView.render(image: nil, kind: c.kind, brand: DistroBrand.of(c), state: nil, size: 512)
        }
        let card = Card(name: bundle.displayName, screen: image, lines: lines(for: bundle),
                        suspended: bundle.exists("state.vzsave"))
        let renderer = ImageRenderer(content: card.frame(width: width))
        // 1x: Quick Look sizes its window from the image's pixel count (it
        // ignores DPI), so a 2x card opened at twice the size, nearly full screen.
        renderer.scale = 1
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        let dir = bundle.file("QuickLook")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appendingPathComponent("Preview.png"), options: .atomic)
    }

    /// The summary lines: what it runs, its resources, network and sharing.
    static func lines(for bundle: MachineBundle) -> [String] {
        let c = bundle.config
        var out: [String] = []
        switch c.kind {
        case .linux:
            if let image = CloudImage.named(c.cloudImage) {
                out.append(image.name)
            } else if let iso = c.installMedia {
                out.append("\(DistroBrand.of(c)?.name ?? "Linux") · installer \((iso as NSString).lastPathComponent)")
            } else {
                out.append(DistroBrand.of(c)?.name ?? "Linux")
            }
        case .macOS: out.append("macOS")
        case .container: out.append("Container · \(c.image ?? "no image")")
        }
        var specs = ["\(c.cpus) CPU\(c.cpus == 1 ? "" : "s")", "\(gb(c.memoryMiB * 1024 * 1024)) memory"]
        if c.kind != .container, let disk = c.diskGiB {
            var d = "\(disk) GB disk"
            if let used = try? bundle.diskURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize {
                d += " (\(gb(UInt64(used))) used)"
            }
            specs.append(d)
        }
        out.append(specs.joined(separator: " · "))
        if c.kind == .container {
            if let ports = c.ports, !ports.isEmpty { out.append("Ports " + ports.joined(separator: ", ")) }
        } else {
            switch c.network {
            case nil, "nat": out.append("Network: shared with Mac")
            case "none": out.append("Network: disconnected")
            case let n?: out.append("Network: bridged (\(n.replacingOccurrences(of: "bridged:", with: "")))")
            }
        }
        let folders = (c.sharedFolders ?? []) + (c.volumes ?? []).map { String($0.split(separator: ":").first ?? "") }
        if !folders.isEmpty {
            out.append("Shares " + folders.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
        }
        return out
    }

    private static func gb(_ bytes: UInt64) -> String {
        let g = Double(bytes) / 1_073_741_824
        return g >= 10 || g == g.rounded() ? "\(Int(g.rounded())) GB" : String(format: "%.1f GB", g)
    }

    private struct Card: View {
        let name: String
        let screen: NSImage
        let lines: [String]
        let suspended: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                Image(nsImage: screen)
                    .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 380)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                HStack(alignment: .firstTextBaseline) {
                    Text(name).font(.system(size: 20, weight: .semibold))
                    Spacer()
                    if suspended {
                        Text("Suspended").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange.opacity(0.25)))
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(lines, id: \.self) { Text($0) }
                }
                .font(.system(size: 13))
                .foregroundStyle(Color(white: 0.75))
            }
            .foregroundStyle(.white)
            .padding(20)
            .background(Color(white: 0.11))
        }
    }
}
