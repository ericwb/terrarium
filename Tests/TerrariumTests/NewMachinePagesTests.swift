import Foundation
import Testing
@testable import Terrarium

@Suite @MainActor struct NewMachinePagesTests {
    @Test func continuesOnceSomethingIsChosen() {
        let m = NewMachineModel()
        m.source = .disc
        m.goOn()
        #expect(m.page == .choose, "no disc yet")
        m.installMedia = URL(fileURLWithPath: "/x/debian.iso")
        m.goOn()
        #expect(m.page == .setUp)

        let c = NewMachineModel()
        c.kind = .container; c.image = " "
        #expect(!c.canContinue)
        c.image = "postgres:16"
        #expect(c.canContinue && c.summary == "postgres 16")
    }

    @Test func openedInstallersSkipTheChoice() {
        let m = NewMachineModel()
        m.prefill(installer: URL(fileURLWithPath: "/x/debian-13-arm64-netinst.iso"))
        #expect(m.page == .setUp && m.summary == "Install Linux" && m.summaryDetail == "debian-13-arm64-netinst.iso")
    }

    @Test func sumsUpTheChoice() throws {
        let m = NewMachineModel()
        m.choose(try #require(CloudImage.named("debian-13")))
        #expect(m.summary == "Debian" && m.summaryDetail.contains("shell only"))
        m.desktop = .gnome
        #expect(m.summary == "Debian with GNOME" && !m.summaryDetail.contains("shell"))
        m.choose(try #require(CloudImage.named("alpine-3.25")))   // has no desktops
        #expect(m.summary == "Alpine Linux" && !m.summaryDetail.contains("shell"))
        m.kind = .macOS
        #expect(m.summary == "macOS" && m.summaryDetail == "Latest version")
    }
}
