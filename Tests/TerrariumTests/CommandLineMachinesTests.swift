import Foundation
import Testing
@testable import Terrarium

@Suite @MainActor struct CommandLineMachinesTests {
    typealias CLI = TerrariumCLI
    private func model(_ args: [String]) throws -> NewMachineModel {
        try CLI.newModel(CLI.parse(args, values: ["name", "user", "desktop", "cpus", "memory", "disk", "container", "ports", "command"],
                                   flags: ["share-home"]))
    }

    @Test func parsesOptionsAnywhere() throws {
        let o = try CLI.parse(["--name", "My Box", "debian", "--cpus=2", "--start"], values: ["name", "cpus"], flags: ["start"])
        #expect(o == .init(values: ["name": "My Box", "cpus": "2"], flags: ["start"], rest: ["debian"]))
        #expect(throws: CLI.CLIError.self) { try CLI.parse(["--nmae", "x"], values: ["name"]) }
        #expect(throws: CLI.CLIError.self) { try CLI.parse(["--name"], values: ["name"]) }
    }

    @Test func sshLeavesTheCommandAlone() throws {
        var s = try CLI.parseSSH(["Box", "ls", "--all", "--user", "x"])
        #expect(s.user == nil && s.machine == "Box" && s.command == ["ls", "--all", "--user", "x"])
        s = try CLI.parseSSH(["--user", "sam", "Box", "--", "ls"])
        #expect(s.user == "sam" && s.machine == "Box" && s.command == ["ls"])
        #expect(try CLI.parseSSH(["--user=sam", "Box"]).user == "sam")
        #expect(throws: CLI.CLIError.self) { try CLI.parseSSH(["--user", "sam"]) }
        #expect(throws: CLI.CLIError.self) { try CLI.parseSSH(["--bogus", "Box"]) }
    }

    @Test func findsSystemsByShortName() {
        #expect(CLI.image(named: "debian")?.id == "debian-13")
        #expect(CLI.image(named: "Ubuntu")?.id == "ubuntu-26.04")
        #expect(CLI.image(named: "ubuntu-24.04")?.id == "ubuntu-24.04")
        #expect(CLI.image(named: "deb") == nil)
        #expect(CLI.image(named: "github-runner") == nil, "needs a token: made in the window")
    }

    @Test func newUsesTheWindowsDefaults() throws {
        let window = NewMachineModel()
        window.choose(try #require(CloudImage.named("debian-13"))); window.desktop = .gnome
        let m = try model(["debian", "--desktop", "gnome", "--user", "sam", "--name", "Web", "--cpus", "1"])
        #expect(m.name == "Web" && m.user == "sam" && m.cpus == 1)
        #expect(m.memoryGiB == window.memoryGiB && m.diskGiB == window.diskGiB)
        #expect(m.config().desktop == "gnome" && m.config().cloudImage == "debian-13")

        let c = try model(["--container", "nginx:latest", "--ports", "8080:80"]).config()
        #expect(c.kind == .container && c.image == "nginx:latest" && c.ports == ["8080:80"])
    }

    @Test(arguments: [
        [], ["nosuchsystem"], ["debian", "extra"], ["debian", "--cpus", "0"], ["debian", "--memory", "lots"], ["debian", "--disk", "1"],
        ["debian", "--desktop", "xfce"], ["alpine", "--desktop", "kde"], ["debian", "--ports", "80:80"], ["debian", "--user", "root"],
        ["debian", "--user", "sam", "--name", "../x"], ["--container", "nginx", "debian"], ["--container", "nginx", "--user", "sam"],
    ])
    func newRefuses(_ args: [String]) { #expect(throws: CLI.CLIError.self) { try model(args) } }

    @Test func findsSnapshots() throws {
        let a = Snapshot(id: "AAAA1111", name: "Before"), b = Snapshot(id: "BBBB2222", name: "Twice"), c = Snapshot(id: "CCCC3333", name: "Twice")
        #expect(try CLI.find("before", in: [a, b, c]) == a)
        #expect(try CLI.find("cccc", in: [a, b, c]) == c)
        #expect(throws: CLI.CLIError.self) { try CLI.find("Twice", in: [a, b, c]) }
        #expect(throws: CLI.CLIError.self) { try CLI.find("cc", in: [a, b, c]) }
    }

    @Test func requestsSurviveTheTrip() throws {
        let r = SnapshotRequest(machine: "m", action: .goBack, snapshot: "s", savingCurrent: false)
        let text = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        #expect(SnapshotRequest.from(Notification(name: SnapshotRequest.notification, object: text)) == r)
        #expect(SnapshotRequest.from(Notification(name: SnapshotRequest.notification, object: "junk")) == nil)
    }

    /// Of a suspended machine: its saved memory belongs with the disk.
    @Test func snapshotsASuspendedMachine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID()).terra")
        defer { try? FileManager.default.removeItem(at: url) }
        var c = MachineConfig(kind: .linux, cpus: 1, memoryMiB: 512); c.diskGiB = 1; c.cloudImage = "debian-13"
        let m = try MachineBundle.create(at: url, config: c), store = SnapshotStore(machine: url)
        #expect(throws: CLI.CLIError.self, "never started") { try CLI.changeStopped(m, .init(machine: c.id, action: .take, name: "A")) }
        m.config.installed = true
        try Data("memory A".utf8).write(to: m.stateURL)
        try CLI.changeStopped(m, .init(machine: c.id, action: .take, name: "A"))
        try Data("memory B".utf8).write(to: m.stateURL)
        try CLI.changeStopped(m, .init(machine: c.id, action: .goBack, snapshot: store.all()[0].id))
        #expect(try String(contentsOf: m.stateURL, encoding: .utf8) == "memory A")
        #expect(store.all().map(\.name) == ["A", "Before going back to A"])
    }
}
