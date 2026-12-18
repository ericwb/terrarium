import Foundation
import Testing
@testable import Terrarium

@Suite struct UpdateCheckerTests {
    @Test(arguments: [
        ("0.4.0", "0.3.3", true), ("0.3.10", "0.3.9", true), ("1.0", "0.9.9", true),
        ("0.3.3", "0.3.3", false), ("1.0", "1.0.0", false), ("0.3.2", "0.3.3", false),
        ("0.4.0-beta", "0.3.9", true), ("0.4.0", "0.4.0-beta", false),
    ])
    func versionOrder(a: String, b: String, newer: Bool) {
        #expect(UpdateChecker.isNewer(a, than: b) == newer)
    }

    @Test @MainActor func decodesAGitHubRelease() throws {
        let json = """
        {"tag_name": "v0.4.0", "html_url": "https://github.com/ericwb/terrarium/releases/tag/v0.4.0",
         "body": "## Download\\nNew things.", "draft": false, "prerelease": false,
         "assets": [
           {"name": "Terrarium-0.4.0-apple-silicon.dmg", "browser_download_url": "https://example.com/a.dmg"},
           {"name": "Terrarium-0.4.0-apple-silicon.dmg.sha256", "browser_download_url": "https://example.com/a.sha256"},
           {"name": "Terrarium-0.4.0-intel.dmg", "browser_download_url": "https://example.com/i.dmg"}]}
        """
        let r = try JSONDecoder().decode(UpdateChecker.Release.self, from: Data(json.utf8))
        #expect(r.version == "0.4.0")
        #expect(r.downloadURL.absoluteString == (Host.isAppleSilicon ? "https://example.com/a.dmg" : "https://example.com/i.dmg"))
    }

    @Test @MainActor func fallsBackToTheReleasePage() throws {
        let json = #"{"tag_name": "0.5.0", "html_url": "https://example.com/release", "body": null, "assets": []}"#
        let r = try JSONDecoder().decode(UpdateChecker.Release.self, from: Data(json.utf8))
        #expect(r.version == "0.5.0")
        #expect(r.downloadURL.absoluteString == "https://example.com/release")
    }

    @Test func releaseNotesBecomePlainText() {
        let md = "## Highlights\r\n\r\n\r\n- **Drop files** onto a VM\n* See [the README](https://example.com) and `terrarium`"
        #expect(UpdateChecker.plainText(md) == "Highlights\n\n• Drop files onto a VM\n• See the README and terrarium")
    }
}
