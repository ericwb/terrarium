import AppKit
import Testing
@testable import Terrarium

@MainActor @Suite struct QuickLookCardTests {
    @Test func cardIsQuickLookSized() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("terrarium-ql-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var c = MachineConfig(kind: .linux, cpus: 2, memoryMiB: 4096)
        c.cloudImage = "debian-13"
        c.diskGiB = 16
        let bundle = try MachineBundle.create(at: dir.appendingPathComponent("Card.terra"), config: c)
        QuickLookCard.write(for: bundle)
        let png = bundle.file("QuickLook/Preview.png")
        let rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: png)))
        // Quick Look opens its window at the image's pixel size.
        #expect(rep.pixelsWide == Int(QuickLookCard.width))
        #expect(rep.pixelsHigh < 700)
    }

    @Test func summaryLines() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("terrarium-ql-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var c = MachineConfig(kind: .linux, cpus: 1, memoryMiB: 1536)
        c.cloudImage = "fedora"
        c.diskGiB = 32
        c.network = "none"
        c.sharedFolders = ["/Users/me/Projects"]
        let lines = QuickLookCard.lines(for: try MachineBundle.create(at: dir.appendingPathComponent("F.terra"), config: c))
        #expect(lines.first == "Fedora Cloud (latest)")
        #expect(lines.contains { $0.hasPrefix("1 CPU · 1.5 GB memory · 32 GB disk") })
        #expect(lines.contains("Network: disconnected"))
        #expect(lines.contains("Shares Projects"))
    }
}
