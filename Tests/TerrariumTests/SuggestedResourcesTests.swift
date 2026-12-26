import Foundation
import Testing
@testable import Terrarium

@Suite struct SuggestedResourcesTests {
    private func ideal(_ kind: MachineKind, _ image: String? = nil, _ desktop: Desktop? = nil) -> SuggestedResources {
        .ideal(kind: kind, image: image.flatMap(CloudImage.named), desktop: desktop)
    }

    @Test func leavesHalfTheMac() {
        let small = ideal(.linux, "fedora", .kde).fitting(cores: 8, memoryGiB: 8, driveGiB: 228)
        #expect(small == .init(cpus: 4, memoryGiB: 4, diskGiB: 64))
        let big = ideal(.linux, "fedora", .kde).fitting(cores: 12, memoryGiB: 24, driveGiB: 460)
        #expect(big == .init(cpus: 6, memoryGiB: 8, diskGiB: 64))
        #expect(ideal(.macOS).fitting(cores: 10, memoryGiB: 16, driveGiB: 460) == .init(cpus: 4, memoryGiB: 8, diskGiB: 80))
        #expect(ideal(.linux, "alpine-3.25").fitting(cores: 2, memoryGiB: 4, driveGiB: 460) == .init(cpus: 1, memoryGiB: 1, diskGiB: 16))
    }

    @Test func shellNeedsLessRoom() {
        #expect(ideal(.linux, "debian-13").diskGiB == 32)
        #expect(ideal(.linux, "debian-13", .gnome).diskGiB == 64)
        #expect(ideal(.linux).diskGiB == 64)   // from a disc
    }

    @Test @MainActor func followsTheChosenMachine() throws {
        let m = NewMachineModel()
        let shell = [m.cpus, m.memoryGiB, m.diskGiB]
        m.choose(try #require(CloudImage.named("alpine-3.25")))
        #expect(m.memoryGiB == 1 && m.diskGiB == 16)
        m.kind = .macOS
        #expect(m.diskGiB == ideal(.macOS).fitting().diskGiB)
        m.kind = .linux
        m.choose(CloudImage.catalog[0])
        #expect([m.cpus, m.memoryGiB, m.diskGiB] == shell)
    }

    @Test @MainActor func keepsWhatYouSet() throws {
        let m = NewMachineModel()
        m.memoryGiB = 2
        m.desktop = .gnome
        #expect(m.memoryGiB == 2)
        #expect(m.cpus == ideal(.linux, nil, .gnome).fitting().cpus)
        m.kind = .macOS
        #expect(m.memoryGiB == 2)
    }

    @Test @MainActor func openedInstallers() {
        let m = NewMachineModel()
        m.prefill(installer: URL(fileURLWithPath: "/tmp/UniversalMac_26.0_Restore.ipsw"))
        #expect(m.memoryGiB == ideal(.macOS).fitting().memoryGiB)
        #expect(m.installMedia != nil)
    }
}
