import Foundation
import Testing
@testable import Terrarium

@Suite @MainActor struct CommandLineTests {
    @Test func appLaunchesAreNotCommands() {
        #expect(TerrariumCLI.run(["/Applications/Terrarium.app/Contents/MacOS/Terrarium"]) == nil)
        #expect(TerrariumCLI.run(["/Applications/Terrarium.app/Contents/MacOS/Terrarium", "--open", "/x.terra"]) == nil)
        #expect(TerrariumCLI.run(["/Applications/Terrarium.app/Contents/MacOS/Terrarium", "-NSDocumentRevisionsDebugMode", "YES"]) == nil)
    }

    @Test func helpRunsAsACommand() {
        #expect(TerrariumCLI.run(["/usr/local/bin/terrarium"]) == 0, "the bare tool prints help")
        #expect(TerrariumCLI.run(["Terrarium", "help"]) == 0)
        #expect(TerrariumCLI.run(["/usr/local/bin/terrarium", "nonsense"]) == 64, "unknown commands fail instead of opening the app")
        #expect(TerrariumCLI.run(["/Applications/Terrarium.app/Contents/MacOS/Terrarium", "nonsense"]) == nil)
    }

    @Test func remoteActionsRoundTrip() throws {
        let (action, id) = try #require(RemoteAction.parse("shut-down 1234-ABCD"))
        #expect(action == .shutDown && id == "1234-ABCD")
        #expect(RemoteAction.parse("force-stop X")?.0 == .forceStop)
        #expect(RemoteAction.parse("suspend X")?.0 == .suspend)
        #expect(RemoteAction.parse("reboot X") == nil)
        #expect(RemoteAction.parse("suspend") == nil)
        #expect(RemoteAction.parse(nil) == nil)
    }

    @Test func findsAMachineByPathAndReportsItsState() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cli-\(UUID())")
        let url = dir.appendingPathComponent("Box.terra")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"{ "kind": "linux", "id": "box-1", "cpus": 1, "memoryMiB": 512 }"#
            .write(to: url.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)

        let m = try TerrariumCLI.machine(named: [url.path, "--wait"])
        #expect(m.config.id == "box-1" && m.displayName == "Box")
        #expect(TerrariumCLI.state(of: m) == "stopped")
        try Data().write(to: m.stateURL)
        #expect(TerrariumCLI.state(of: m) == "suspended")
    }

    @Test func explainsBadMachineNames() {
        #expect(throws: TerrariumCLI.CLIError.self) { try TerrariumCLI.machine(named: []) }
        #expect(throws: TerrariumCLI.CLIError.self) { try TerrariumCLI.machine(named: ["/nonexistent/Nope.terra"]) }
        #expect(throws: TerrariumCLI.CLIError.self) { try TerrariumCLI.machine(named: ["no machine has this name 7f3a"]) }
    }
}
