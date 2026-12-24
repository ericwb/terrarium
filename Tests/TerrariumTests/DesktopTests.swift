import AppKit
import Foundation
import Testing
@testable import Terrarium

@Suite struct DesktopTests {
    private func image(_ id: String) throws -> CloudImage { try #require(CloudImage.named(id)) }

    @Test func offeredOnlyWhereSupported() throws {
        for id in ["ubuntu-26.04", "ubuntu-24.04", "debian-13", "fedora", "almalinux-10", "rocky-10", "centos-stream-10",
                   "opensuse-tumbleweed"] {
            #expect(Desktop.available(for: try image(id)) == [.kde, .gnome], "\(id)")
        }
        for id in ["github-runner-ubuntu-24.04", "alpine-3.25", "arch"] {
            #expect(Desktop.available(for: try image(id)).isEmpty, "\(id)")
        }
    }

    @Test(arguments: ["ubuntu-26.04", "debian-13", "fedora", "almalinux-10", "opensuse-tumbleweed"], Desktop.allCases)
    func scriptIsValidBash(id: String, desktop: Desktop) throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: f) }
        try desktop.script(for: try image(id)).write(to: f, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-n", f.path]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    @Test func onlyKDEOnEnterpriseLinuxAddsEPEL() throws {
        #expect(Desktop.kde.script(for: try image("rocky-10")).contains("install epel-release"))
        #expect(!Desktop.gnome.script(for: try image("rocky-10")).contains("epel"))
        #expect(!Desktop.kde.script(for: try image("fedora")).contains("install epel-release"))
    }

    /// Feeds real package manager output through the script's own progress readers.
    @Test(arguments: [
        ("[ 12/200] foo-1.0 100% | 1.2 MiB/s", "6 Downloading"),              // dnf 5
        ("(50/200): foo-1.0.aarch64.rpm  1.2 MB/s | 34 kB  00:00", "25 Downloading"),   // dnf 4
        ("Running transaction\n  Installing       : foo-1.0.aarch64     100/200 ", "50 Installing"),
        ("Total   12 MB/s", ""),
    ])
    func readsDnfProgress(output: String, expected: String) throws {
        try expect("watch_dnf", reading: output, says: expected)
    }

    @Test(arguments: [
        ("4 new packages to install.\nPreloading: tree-2.3.2-1.3.aarch64.rpm [done]", "25 Downloading"),
        ("(3/4) Installing: tree-2.3.2-1.3.aarch64 [..done]", "75 Installing"),
        ("Preloading: tree-2.3.2-1.3.aarch64.rpm [done]", ""),   // total unknown
    ])
    func readsZypperProgress(output: String, expected: String) throws {
        try expect("watch_zypper", reading: output, says: expected)
    }

    private func expect(_ reader: String, reading output: String, says expected: String) throws {
        let script = Desktop.gnome.script(for: try image("almalinux-10"))
        let start = try #require(script.range(of: "\(reader)() {"))
        let end = try #require(script.range(of: "\n}\n", range: start.upperBound..<script.endIndex))
        let p = Process(), out = Pipe(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "say() { echo \"$1 $2\"; }\n\(script[start.lowerBound..<end.upperBound])\(reader)"]
        p.standardInput = input; p.standardOutput = out
        try p.run()
        input.fileHandleForWriting.write(Data((output + "\n").utf8)); try input.fileHandleForWriting.close()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(expected.isEmpty ? said.isEmpty : said.hasPrefix(expected), "\(said)")
    }

    @Test func userDataInstallsTheSetupService() throws {
        var ci = CloudInit(user: "sam", password: "pw", hostname: "h", instanceID: "i", sshKeys: [])
        #expect(!ci.userData().contains("terrarium-desktop"))
        ci.desktopScript = Desktop.gnome.script(for: try image("ubuntu-26.04"))
        let y = ci.userData()
        #expect(y.components(separatedBy: "\nwrite_files:").count == 2)
        #expect(y.contains("DPkg::Lock::Timeout"))
        #expect(y.contains("  - path: \(Desktop.unitPath)\n    permissions: '0644'"))
        #expect(y.contains("  - [systemctl, enable, --now, --no-block, terrarium-desktop.service]"))
        #expect(Desktop.unit.contains("ConditionPathExists=!\(Desktop.readyPath)"))
    }

    /// YAML keeps only the last of two equal keys, which once dropped openSUSE's sudo setting.
    @Test func desktopKeepsTheOtherFiles() throws {
        var ci = CloudInit(family: .suse, user: "sam", password: "pw", hostname: "h", instanceID: "i", sshKeys: [])
        for script in [nil, Desktop.kde.script(for: try image("opensuse-tumbleweed"))] {
            ci.desktopScript = script
            let y = ci.userData()
            #expect(y.components(separatedBy: "\nwrite_files:").count == 2)
            #expect(y.contains("Defaults:sam !targetpw"))
        }
    }

    /// Runs the real script with its installer and system commands stubbed out.
    @Test(arguments: [(0, "ready"), (1, "failed")])
    func scriptReportsItsOutcome(status: Int, message: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let port = dir.appendingPathComponent("port")
        FileManager.default.createFile(atPath: port.path, contents: nil)
        var text = Desktop.gnome.script(for: try image("debian-13"))
        for (path, name) in [("/dev/virtio-ports/\(Desktop.portName)", "port"), (Desktop.logPath, "log"),
                             (Desktop.readyPath, "ready"),
                             ("/etc/plasma-setup-done", "plasma")] {
            text = text.replacingOccurrences(of: path, with: dir.appendingPathComponent(name).path)
        }
        text = text.replacingOccurrences(of: "for home in /home/*", with: "for home in")
            .replacingOccurrences(of: "set -euo pipefail\n", with: """
            set -euo pipefail
            apt-get() { return \(status); }; dpkg() { :; }; cloud-init() { :; }
            systemctl() { [ "$1" != reboot ] || touch "\(dir.path)/rebooted"; }; sleep() { command sleep 0.1; }

            """)
        let f = dir.appendingPathComponent("setup.sh")
        try text.write(to: f, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [f.path]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == status)
        // A real port keeps every message; this plain file keeps the last one.
        #expect(try String(contentsOf: port, encoding: .utf8) == message + "\n")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("rebooted").path) == (status == 0))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ready").path) == (status == 0))
    }

    @Test func messages() {
        #expect(SetupMessage(line: "step 42 Installing GNOME…") == .step("Installing GNOME…", fraction: 0.42))
        #expect(SetupMessage(line: "step - Finishing up…") == .step("Finishing up…", fraction: nil))
        #expect(SetupMessage(line: "step 900 x") == .step("x", fraction: nil))
        #expect(SetupMessage(line: "ready\r") == .ready)
        #expect(SetupMessage(line: "failed") == .failed)
        #expect(SetupMessage(line: "garbage") == nil)
        #expect(SetupMessage(line: "") == nil)
    }

    @Test @MainActor func choosingADesktopRaisesMemoryAndPutsItBack() throws {
        let m = NewMachineModel()
        m.memoryGiB = 2
        m.desktop = .gnome
        #expect(m.memoryGiB > 2)
        #expect(m.config().desktop == "gnome")
        m.desktop = .kde
        m.desktop = nil
        #expect(m.memoryGiB == 2)
        #expect(m.config().desktop == nil)
    }

    @Test @MainActor func aDesktopIsDroppedWhereItIsNotOffered() throws {
        let m = NewMachineModel()
        m.desktop = .kde
        m.choose(try image("alpine-3.25"))
        #expect(m.config().desktop == nil)
        m.choose(try image("fedora"))
        #expect(m.config().desktop == "kde")
    }

    /// Every desktop the wizard offers has its screenshot.
    @Test func previewsExist() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/Desktops").standardizedFileURL
        for image in CloudImage.catalog {
            for desktop in Desktop.available(for: image) {
                let file = dir.appendingPathComponent(desktop.previewName(on: image) + ".jpg")
                #expect(NSImage(contentsOf: file) != nil, "\(file.lastPathComponent)")
            }
        }
    }

    /// The Shell only card has room for 43 characters across.
    @Test func shellPreviewFitsItsCard() throws {
        for image in CloudImage.catalog where image.role == .plain {
            let lines = ShellPreview.console(for: image).components(separatedBy: "\n")
            #expect(lines.count == 11 && lines.allSatisfy { $0.count <= 43 }, "\(image.id)")
        }
        #expect(ShellPreview.console(for: try image("debian-13")).hasPrefix("Debian GNU/Linux 13 debian tty1\n"))
        #expect(ShellPreview.console(for: try image("fedora")).hasPrefix("Fedora Linux fedora tty1\n"))
        #expect(ShellPreview.console(for: try image("rocky-10")).hasSuffix("[user@rocky ~]$ "))
    }
}
