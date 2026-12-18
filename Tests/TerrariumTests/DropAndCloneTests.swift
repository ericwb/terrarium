import Foundation
import Testing
@testable import Terrarium

@Suite struct SeedRenewalTests {
    func readSeed(_ iso: URL) throws -> [String: String] {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("seed-read-\(UUID())")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mount) }
        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", mount.path, iso.path]
        try attach.run(); attach.waitUntilExit()
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", "-quiet", mount.path]
            try? detach.run(); detach.waitUntilExit()
        }
        var files: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: mount.path) where !name.hasPrefix(".") {
            files[name] = try String(contentsOf: mount.appendingPathComponent(name), encoding: .utf8)
        }
        return files
    }

    @Test func renewKeepsTheAccountAndChangesTheIdentity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let iso = dir.appendingPathComponent("seed.iso")
        let original = CloudInit(family: .debian, user: "tester", password: "pw", hostname: "debian-13",
                                 instanceID: "iid-old", sshKeys: ["ssh-ed25519 AAAA test"])
        try original.writeSeed(to: iso)
        let before = try readSeed(iso)

        try CloudInit.renewSeed(iso, instanceID: "iid-new", hostname: "debian-13-copy")
        let after = try readSeed(iso)

        #expect(after["meta-data"] == "instance-id: iid-new\nlocal-hostname: debian-13-copy\n")
        #expect(after["user-data"]?.contains("hostname: 'debian-13-copy'") == true)
        #expect(after["user-data"]?.contains("hostname: 'debian-13'\n") == false)
        // Everything else is unchanged: account, password hash, keys, network.
        let strip = { (s: String?) in s?.replacingOccurrences(of: #"(?m)^hostname: .*$"#, with: "", options: .regularExpression) }
        #expect(strip(after["user-data"]) == strip(before["user-data"]))
        #expect(after["network-config"] == before["network-config"])
        #expect(Set(after.keys) == Set(before.keys))
    }
}

@Suite struct DroppedNameTests {
    @Test func picksAFreeName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(VMSession.unusedURL(for: "notes.txt", in: dir).lastPathComponent == "notes.txt")
        try Data().write(to: dir.appendingPathComponent("notes.txt"))
        #expect(VMSession.unusedURL(for: "notes.txt", in: dir).lastPathComponent == "notes 2.txt")
        try Data().write(to: dir.appendingPathComponent("notes 2.txt"))
        #expect(VMSession.unusedURL(for: "notes.txt", in: dir).lastPathComponent == "notes 3.txt")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("project"), withIntermediateDirectories: true)
        #expect(VMSession.unusedURL(for: "project", in: dir).lastPathComponent == "project 2")
    }
}
