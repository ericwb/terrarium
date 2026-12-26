import Foundation
import Testing
@testable import Terrarium

@Suite struct TerminalLoginTests {
    private let fm = FileManager.default
    private func folder() throws -> URL {
        let d = fm.temporaryDirectory.appendingPathComponent("login-\(UUID().uuidString)")
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Runs the real script with a stand-in for ssh that prints its arguments.
    @Test func scriptPassesOddPathsThrough() throws {
        let d = try folder(); defer { try? fm.removeItem(at: d) }
        let text = TerminalLogin.script(user: "sam", ip: "192.168.64.5", machineID: "ID-1", keys: ["/Users/o'hara/my key"],
                                        knownHosts: "/Users/o'hara/Library/Application Support/Terrarium/known_hosts")
        let file = d.appendingPathComponent("It's $HOME.command")
        try text.replacingOccurrences(of: "exec /usr/bin/ssh", with: "exec /usr/bin/printf '%s\\n'")
            .replacingOccurrences(of: "\nclear\n", with: "\n").write(to: file, atomically: true, encoding: .utf8)
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [file.path]; p.standardOutput = out
        try p.run()
        let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
        p.waitUntilExit()
        #expect(lines.contains("/Users/o'hara/my key"))
        #expect(lines.contains("UserKnownHostsFile=\"/Users/o'hara/Library/Application Support/Terrarium/known_hosts\""))
        #expect(lines.suffix(3) == ["-l", "sam", "192.168.64.5"])
        #expect(!fm.fileExists(atPath: file.path))   // it removes itself
    }

    @Test func onlyCompleteKeyPairsUsualOnesFirst() throws {
        let d = try folder(); defer { try? fm.removeItem(at: d) }
        for f in ["github", "github.pub", "id_ed25519", "id_ed25519.pub", "orphan.pub", "config"] { try Data().write(to: d.appendingPathComponent(f)) }
        #expect(TerminalLogin.keyFiles(in: d) == ["id_ed25519", "github"].map { d.appendingPathComponent($0).path })
    }

    @Test func findsTheAccountInTheSeed() throws {
        let d = try folder(); defer { try? fm.removeItem(at: d) }
        let seed = d.appendingPathComponent("seed.iso")
        try CloudInit(user: "sam", password: "x", hostname: "box", instanceID: "1", sshKeys: []).writeSeed(to: seed)
        #expect(CloudInit.user(inSeed: seed) == "sam")
        #expect(CloudInit.user(inSeed: d.appendingPathComponent("missing.iso")) == nil)
    }
}
