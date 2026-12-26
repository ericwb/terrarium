import Foundation
import Testing
@testable import Terrarium

@Suite struct MachineLauncherTests {
    @Test func aliasHasTheNameAndLinksToTheApp() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("launcher-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Terrarium.app"), program = app.appendingPathComponent("Contents/MacOS/Terrarium")
        try fm.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("app".utf8).write(to: program)

        let folder = dir.appendingPathComponent("Dock")
        _ = try MachineLauncher.makeAlias(named: "Old name", id: "1", app: app, in: folder)
        let alias = try MachineLauncher.makeAlias(named: "Ubuntu 26.04", id: "1", app: app, in: folder)
        #expect(alias.lastPathComponent == "Ubuntu 26.04.app")
        #expect(try Data(contentsOf: alias.appendingPathComponent("Contents/MacOS/Terrarium")) == Data("app".utf8))
        #expect(try fm.contentsOfDirectory(atPath: folder.appendingPathComponent("1").path) == ["Ubuntu 26.04.app"])

        // Cleaning up must not follow the link into the real app.
        try fm.removeItem(at: folder.appendingPathComponent("1"))
        #expect(fm.fileExists(atPath: program.path))
    }
}
