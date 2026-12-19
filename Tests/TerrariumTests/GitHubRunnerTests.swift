import Foundation
import Testing
@testable import Terrarium

@Suite struct GitHubRunnerTests {
    @Test(arguments: [
        ("ericwb/terrarium", "https://github.com/ericwb/terrarium", "repos/ericwb/terrarium/actions/runners/registration-token"),
        ("https://github.com/ericwb/terrarium.git", "https://github.com/ericwb/terrarium", "repos/ericwb/terrarium/actions/runners/registration-token"),
        ("github.com/acme/", "https://github.com/acme", "orgs/acme/actions/runners/registration-token"),
        ("  acme-corp  ", "https://github.com/acme-corp", "orgs/acme-corp/actions/runners/registration-token"),
    ])
    func targets(text: String, url: String, path: String) throws {
        let t = try #require(GitHubRunner.Target(text))
        #expect(t.url == url)
        #expect(t.tokenPath == path)
    }

    @Test func rejectsWhatIsntARepoOrOrg() {
        for bad in ["", "a/b/c", "owner/repo name", "-x", "owner/$(rm -rf)", "https://gitlab.com/a/b/c"] {
            #expect(GitHubRunner.Target(bad) == nil, "\(bad)")
        }
    }

    @Test func labelsSplitOnCommasAndSpaces() {
        #expect(GitHubRunner.labels("terrarium, gpu  big,,") == ["terrarium", "gpu", "big"])
        #expect(GitHubRunner.labels("") == [])
    }

    @Test func findsTheChecksumInReleaseNotes() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "B", count: 64)
        let notes = """
        ## Linux arm64
        <!-- BEGIN SHA linux-x64 -->\(a)<!-- END SHA linux-x64 -->
        <!-- BEGIN SHA linux-arm64 -->\(b)<!-- END SHA linux-arm64 -->
        """
        #expect(GitHubRunner.sha256(in: notes, platform: "linux-x64") == a)
        #expect(GitHubRunner.sha256(in: notes, platform: "linux-arm64") == b.lowercased())
        #expect(GitHubRunner.sha256(in: notes, platform: "linux-arm") == nil)
    }

    func setup() -> GitHubRunner.Setup {
        GitHubRunner.Setup(url: "https://github.com/acme/app", token: "AAAATOKEN", name: "ci-1",
                           labels: ["terrarium", "it's"], tarball: URL(string: "https://example.com/actions-runner-linux-arm64-2.0.tar.gz")!,
                           sha256: String(repeating: "c", count: 64))
    }

    @Test func userDataInstallsAndRegistersTheRunner() {
        var ci = CloudInit(family: .debian, user: "builder", password: "pw", hostname: "ci-1", instanceID: "i", sshKeys: [])
        ci.runner = setup()
        let y = ci.userData()
        #expect(y.contains("packages: [git, curl, jq, unzip, build-essential]"))
        #expect(!y.contains("docker"), "Docker crashes the guest kernel on first boot")
        #expect(y.contains("  - path: \(GitHubRunner.scriptPath)\n    permissions: '0700'\n    content: |\n      #!/bin/bash\n"))
        #expect(y.contains("  - [bash, \(GitHubRunner.scriptPath)]"))
        #expect(y.contains("  - path: /etc/apt/apt.conf.d/90terrarium-lock-timeout\n    content: |\n      DPkg::Lock::Timeout \"600\";\n"),
                "apt waits for the first-boot updates instead of failing")
        #expect(y.components(separatedBy: "write_files:").count == 2, "one write_files key")
        // Every script line sits inside the YAML block (indented), so nothing leaks out as YAML.
        let block = y.components(separatedBy: "permissions: '0700'\n    content: |\n")[1].components(separatedBy: "runcmd:")[0]
        #expect(block.split(separator: "\n").allSatisfy { $0.hasPrefix("      ") })
    }

    @Test func scriptQuotesValuesAndVerifiesTheDownload() {
        let s = GitHubRunner.script(setup(), user: "builder")
        #expect(s.contains("--token 'AAAATOKEN'"))
        #expect(s.contains("--labels 'terrarium,it'\\''s'"), "single quotes are escaped for the shell")
        #expect(s.contains("echo '\(String(repeating: "c", count: 64))  runner.tar.gz' | sha256sum -c -"))
        #expect(s.contains("sudo -u \"$U\" ./config.sh --unattended --replace"))
        #expect(s.contains("if [ -f \"$D/.runner\" ]"), "a copy drops the original's registration")
        #expect(s.contains("retry ./bin/installdependencies.sh"))
    }

    @Test func runcmdRunsEvenWithoutSharedFolders() {
        var ci = CloudInit(family: .debian, user: "builder", password: "pw", hostname: "ci-1", instanceID: "i", sshKeys: [])
        ci.mountShared = false
        ci.runner = setup()
        #expect(ci.userData().contains("runcmd:\n  - [mkdir, -p, /mnt/terrarium]\n  - [bash, \(GitHubRunner.scriptPath)]\n"))
    }

    @Test func theRunnerHasItsOwnBrand() {
        #expect(DistroBrand.matching("github-runner-ubuntu-24.04")?.logo == "githubactions")
        #expect(DistroBrand.matching("ubuntu-24.04")?.logo == "ubuntu")
    }
}
