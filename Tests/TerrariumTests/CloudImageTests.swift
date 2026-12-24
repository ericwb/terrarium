import Foundation
import Testing
@testable import Terrarium

@Suite struct CatalogTests {
    @Test func idsAreUnique() {
        let ids = CloudImage.catalog.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func fixedSourcesAreHTTPSAndMatchTheirArchitecture() {
        for image in CloudImage.catalog {
            guard case let .fixed(arm, x86) = image.source else { continue }
            #expect(x86.scheme == "https", "\(image.id)")
            #expect(x86.lastPathComponent.contains("x86_64") || x86.lastPathComponent.contains("amd64"), "\(image.id)")
            guard let arm else { continue }   // Intel only
            #expect(arm.scheme == "https", "\(image.id)")
            #expect(arm != x86, "\(image.id) uses one URL for both architectures")
            #expect(arm.lastPathComponent.contains("aarch64") || arm.lastPathComponent.contains("arm64"), "\(image.id)")
        }
    }

    @Test func intelOnlyImagesAreHiddenOnAppleSilicon() throws {
        let arch = try #require(CloudImage.named("arch"))
        #expect(arch.isAvailable == !Host.isAppleSilicon)
        #expect(CloudImage.available.contains(arch) == !Host.isAppleSilicon)
        #expect(CloudImage.named("debian-13")?.isAvailable == true)
    }

    @Test func anIntelOnlyImageNeverFallsThroughToAnotherLookup() async throws {
        let arch = try #require(CloudImage.named("arch"))
        guard Host.isAppleSilicon else { return }
        #expect(arch.cachedFile == nil)
        await #expect(throws: (any Error).self) { try await arch.resolveURL() }
    }

    @Test func everyImageHasABrand() {
        for image in CloudImage.catalog {
            #expect(DistroBrand.matching(image.id) != nil, "\(image.id)")
        }
    }

    @Test func ubuntuIsOneCardWithTwoVersions() throws {
        let cards = CloudImage.distributions.map(\.title)
        #expect(Set(cards).count == cards.count)
        #expect(CloudImage.distributions.first?.id == "ubuntu-26.04")
        let old = try #require(CloudImage.named("ubuntu-24.04"))
        #expect(old.versions.map(\.id) == ["ubuntu-26.04", "ubuntu-24.04"])
        // The runner is Ubuntu underneath, but its own card.
        #expect(CloudImage.named("github-runner-ubuntu-24.04")?.versions.count == 1)
    }

    @Test func cardsAreTellableApart() {
        let labels = CloudImage.catalog.map { "\($0.title) \($0.detail)" }
        #expect(Set(labels).count == labels.count)
        #expect(CloudImage.named("ubuntu-24.04")?.title == "Ubuntu")
        #expect(CloudImage.named("github-runner-ubuntu-24.04")?.title == "GitHub Runner")
    }
}

@Suite struct ChecksumTests {
    let a64 = String(repeating: "a", count: 64)
    let b128 = String(repeating: "b", count: 128)

    @Test func gnuFormats() {
        #expect(CloudImage.digest(in: "\(a64)  disk.img\n", for: "disk.img") == a64)
        #expect(CloudImage.digest(in: "\(a64) *disk.img\n", for: "disk.img") == a64)
        #expect(CloudImage.digest(in: "\(a64)  ./disk.img\n", for: "disk.img") == a64)
    }

    @Test func picksTheRightFileFromAList() {
        let c64 = String(repeating: "c", count: 64)
        let text = "\(c64)  other.img\n\(a64)  disk.img\n"
        #expect(CloudImage.digest(in: text, for: "disk.img") == a64)
        #expect(CloudImage.digest(in: text, for: "missing.img") == nil)
    }

    @Test func bsdFormatInsidePGPArmor() {
        let text = """
        -----BEGIN PGP SIGNED MESSAGE-----
        Hash: SHA256

        # disk.qcow2: 123 bytes
        SHA256 (disk.qcow2) = \(a64.uppercased())
        -----BEGIN PGP SIGNATURE-----
        iQIzBAEBCAAdFiEE
        -----END PGP SIGNATURE-----
        """
        #expect(CloudImage.digest(in: text, for: "disk.qcow2") == a64)
    }

    @Test func loneHashFile() {
        #expect(CloudImage.digest(in: "\(b128)\n", for: "anything.qcow2") == b128)
        #expect(CloudImage.digest(in: "\(b128)\n\(b128)\n", for: "x") == nil)   // ambiguous
    }

    @Test func rejectsNonDigests() {
        #expect(CloudImage.digest(in: "abc123  disk.img\n", for: "disk.img") == nil)
    }

    @Test func hashesFilesWithTheAlgorithmOfTheExpectedDigest() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("terrarium-test-\(UUID()).txt")
        defer { try? FileManager.default.removeItem(at: f) }
        try Data("abc".utf8).write(to: f)
        let sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let sha512 = "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
        #expect(try CloudImage.digest(of: f, like: sha256) == sha256)
        #expect(try CloudImage.digest(of: f, like: sha512) == sha512)
    }
}

@Suite struct DistroBrandTests {
    @Test(arguments: [
        ("ubuntu-24.04.1-live-server-arm64.iso", "Ubuntu"),
        ("debian-13.8.0-arm64-netinst.iso", "Debian"),
        ("Fedora-Server-dvd-aarch64-45.iso", "Fedora"),
        ("archlinux-2026.12.01-x86_64.iso", "Arch Linux"),
        ("linuxmint-22-cinnamon-64bit.iso", "Linux Mint"),
        ("openSUSE-Tumbleweed-DVD-aarch64-Current.iso", "openSUSE"),
    ])
    func recognizesInstallers(file: String, name: String) {
        #expect(DistroBrand.matching(file)?.name == name)
    }

    @Test func architectureWordsAreNotDistributions() {
        #expect(DistroBrand.matching("nixos-minimal-aarch64.iso") == nil)
        #expect(DistroBrand.matching("my-custom-image.iso") == nil)
    }

    @Test func onlyLinuxMachinesHaveBrands() {
        var c = MachineConfig(kind: .linux, cpus: 2, memoryMiB: 2048)
        c.cloudImage = "fedora"
        #expect(DistroBrand.of(c)?.name == "Fedora")
        c.kind = .macOS
        #expect(DistroBrand.of(c) == nil)
    }
}
