import Foundation
import Testing
@testable import Terrarium

@Suite struct LeaseTests {
    let leases = """
    {
    \tname=ubuntu
    \tip_address=192.168.64.5
    \thw_address=1,2:f:aa:1:2:3
    \tidentifier=1,2:f:aa:1:2:3
    \tlease=0x6b000001
    }
    {
    \tname=ubuntu
    \tip_address=192.168.64.9
    \thw_address=1,2:f:aa:1:2:3
    \tidentifier=1,2:f:aa:1:2:3
    \tlease=0x6b000100
    }
    {
    \tname=t-alpine
    \tip_address=192.168.64.7
    \thw_address=ff,d2:c:80:eb:0:1:0:1:32:b6:35:8d:2a:de:d2:c:80:eb
    \tidentifier=ff,d2:c:80:eb:0:1:0:1:32:b6:35:8d:2a:de:d2:c:80:eb
    \tlease=0x6b000050
    }
    """

    @Test func newestLeaseWinsAndLeadingZerosDontMatter() {
        #expect(Networking.ipAddress(forMAC: "02:0f:AA:01:02:03", inLeases: leases) == "192.168.64.9")
    }

    @Test func duidClientsMatchByTheirTrailingMAC() {
        #expect(Networking.ipAddress(forMAC: "2a:de:d2:0c:80:eb", inLeases: leases) == "192.168.64.7")
    }

    @Test func unknownMAC() {
        #expect(Networking.ipAddress(forMAC: "02:00:00:00:00:99", inLeases: leases) == nil)
        // The DUID's own prefix bytes must not count as a match.
        #expect(Networking.ipAddress(forMAC: "d2:0c:80:eb:00:01", inLeases: leases) == nil)
    }
}

@MainActor @Suite struct NamingTests {
    @Test(arguments: [("ubuntu:latest", "ubuntu"), ("postgres:16", "postgres 16"), ("ghcr.io/acme/web-api:2.1", "web-api 2.1"),
                      ("redis@sha256:abcdef", "redis"), ("localhost:5000/app", "app"), ("library/nginx", "nginx"),
                      ("", "Container"), ("   ", "Container")])
    func containerNames(image: String, name: String) {
        #expect(NewMachineModel.containerName(image) == name)
    }

    @Test(arguments: [("ubuntu-24.04.1-live-server-arm64.iso", "Ubuntu 24.04.1 Server"),
                      ("debian-13.8.0-arm64-netinst.iso", "Debian 13.8.0"), ("aarch64.iso", "Linux")])
    func installerNames(file: String, name: String) {
        #expect(NewMachineModel.linuxName(URL(fileURLWithPath: "/tmp/\(file)")) == name)
    }

    @Test func macNames() {
        #expect(NewMachineModel.macName(URL(fileURLWithPath: "/x/UniversalMac_15.2_24C101_Restore.ipsw")) == "macOS 15.2")
        #expect(NewMachineModel.macName(URL(fileURLWithPath: "/x/restore.ipsw")) == "macOS")
    }
}

/// Finder copies get a new identity; moves and renames keep theirs.
@Suite(.serialized) struct CopyDetectionTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("terrarium-copies-\(UUID())")

    func make(_ name: String) throws -> MachineBundle {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let b = try MachineBundle.create(at: dir.appendingPathComponent(name), config: MachineConfig(kind: .container, cpus: 1, memoryMiB: 256))
        b.config.macAddress = "02:11:22:33:44:55"
        try b.save()
        return b
    }

    func copy(_ from: URL, _ to: String) throws -> URL {
        let dst = dir.appendingPathComponent(to)
        try FileManager.default.copyItem(at: from, to: dst)
        return dst
    }

    @Test func copyIsRenewedOriginalIsNot() throws {
        let original = try make("A.terra")
        let id = original.config.id
        let copyURL = try copy(original.url, "A copy.terra")

        let c = try MachineBundle(url: copyURL)
        #expect(c.renewIdentityIfCopied())
        #expect(c.config.id != id)
        #expect(c.config.macAddress == nil)
        // It's saved, and the copy is now its own machine.
        #expect(try MachineBundle(url: copyURL).config.id == c.config.id)
        #expect(!(try MachineBundle(url: copyURL)).renewIdentityIfCopied())

        let o = try MachineBundle(url: original.url)
        #expect(!o.renewIdentityIfCopied())
        #expect(o.config.id == id && o.config.macAddress == "02:11:22:33:44:55")
    }

    @Test func movesAndRenamesKeepTheirIdentity() throws {
        let original = try make("B.terra")
        let id = original.config.id
        let moved = dir.appendingPathComponent("Renamed.terra")
        try FileManager.default.moveItem(at: original.url, to: moved)
        let b = try MachineBundle(url: moved)
        #expect(!b.renewIdentityIfCopied())
        #expect(b.config.id == id)
        #expect(try MachineBundle(url: moved).config.home == moved.standardizedFileURL.path)
    }

    @Test func copyWhoseOriginalIsGoneKeepsItsIdentity() throws {
        let original = try make("C.terra")
        let id = original.config.id
        let copyURL = try copy(original.url, "C2.terra")
        try FileManager.default.removeItem(at: original.url)
        let c = try MachineBundle(url: copyURL)
        #expect(!c.renewIdentityIfCopied())
        #expect(c.config.id == id)
    }
}
