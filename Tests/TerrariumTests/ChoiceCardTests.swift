import AppKit
import Testing
@testable import Terrarium

@Suite struct ChoiceCardTests {
    private var logos: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Logos")
    }

    @Test func everyCardHasItsLogoFile() {
        let names = PopularImage.all.map(\.logo) + CloudImage.catalog.compactMap { DistroBrand.matching($0.id)?.logo }
        for name in names {
            #expect(FileManager.default.fileExists(atPath: logos.appendingPathComponent("\(name).png").path), "\(name)")
        }
    }

    @Test func darkBrandsAreLightenedOnDarkCards() {
        for p in PopularImage.all { #expect(p.color.readableOnDark.brightnessSeen > 0.45, "\(p.title)") }
        for c in CloudImage.catalog {
            #expect((DistroBrand.matching(c.id)?.color.readableOnDark.brightnessSeen ?? 0) > 0.45, "\(c.id)")
        }
    }

    @Test @MainActor func suggestedPortsFollowTheImageButTypedOnesStay() throws {
        let nginx = try #require(PopularImage.all.first { $0.title == "nginx" })
        let ubuntu = try #require(PopularImage.all.first { $0.title == "Ubuntu" })
        let m = NewMachineModel()
        m.choose(nginx)
        #expect(m.ports == "8080:80")
        m.choose(ubuntu)
        #expect(m.ports == "")
        m.ports = "9000:9000"
        m.choose(nginx)
        #expect(m.ports == "9000:9000")
    }

    @Test @MainActor func choosingADistributionLeavesDiscInstall() throws {
        let m = NewMachineModel()
        m.source = .disc
        let debian = try #require(CloudImage.named("debian-13"))
        m.choose(debian)
        #expect(m.source == .ready)
        #expect(m.config().cloudImage == "debian-13")
    }
}
