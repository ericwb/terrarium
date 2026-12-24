import Foundation

/// Ready-made GitHub Actions runners: an Ubuntu cloud image whose first boot
/// downloads GitHub's runner, registers it with a repository or organization,
/// and installs it as a service.
///
/// The registration token comes from the user's `gh` sign-in (or is pasted in),
/// is used once on first boot and expires within an hour; after that the
/// runner's own credentials live only inside the VM.
enum GitHubRunner {
    /// Where the runner registers: "owner/repo" or an organization.
    struct Target: Equatable {
        let owner: String
        let repo: String?

        /// Accepts "owner/repo", "org", and github.com URLs of either.
        init?(_ text: String) {
            var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["https://", "http://"] where s.lowercased().hasPrefix(prefix) { s.removeFirst(prefix.count) }
            if s.lowercased().hasPrefix("github.com/") { s.removeFirst("github.com/".count) }
            if s.hasSuffix(".git") { s.removeLast(4) }
            let parts = s.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let valid = #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#
            guard (1...2).contains(parts.count),
                  parts.allSatisfy({ $0.range(of: valid, options: .regularExpression) != nil }) else { return nil }
            owner = parts[0]
            repo = parts.count == 2 ? parts[1] : nil
        }

        var url: String { "https://github.com/\(owner)" + (repo.map { "/\($0)" } ?? "") }
        var tokenPath: String {
            repo.map { "repos/\(owner)/\($0)/actions/runners/registration-token" }
                ?? "orgs/\(owner)/actions/runners/registration-token"
        }
        var description: String { repo.map { "\(owner)/\($0)" } ?? "the \(owner) organization" }
    }

    /// Everything the first boot needs.
    struct Setup: Equatable {
        var url: String
        var token: String
        var name: String
        var labels: [String]
        var tarball: URL
        var sha256: String
    }

    /// "terrarium, gpu ,  big" → ["terrarium", "gpu", "big"]
    static func labels(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { !$0.isEmpty }
    }

    // MARK: Preparing (on the Mac, at creation)

    static func prepare(target: Target, labels: [String], name: String, token pasted: String) async throws -> Setup {
        let release = try await latestRelease()
        var token = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { token = try await registrationToken(for: target) }
        return Setup(url: target.url, token: token, name: name, labels: labels,
                     tarball: release.url, sha256: release.sha256)
    }

    /// The newest runner for this Mac's architecture, with the SHA-256 GitHub
    /// lists in the release notes.
    static func latestRelease() async throws -> (url: URL, sha256: String) {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/actions/runner/releases/latest")!, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw VMError("Couldn’t look up the latest GitHub Actions runner (GitHub answered \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        struct Release: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let body: String?
            let assets: [Asset]
        }
        let r = try JSONDecoder().decode(Release.self, from: data)
        let platform = Host.isAppleSilicon ? "linux-arm64" : "linux-x64"
        guard let asset = r.assets.first(where: { $0.name.hasPrefix("actions-runner-\(platform)-") && $0.name.hasSuffix(".tar.gz") }),
              let sha = sha256(in: r.body ?? "", platform: platform) else {
            throw VMError("The latest GitHub Actions runner release has no \(platform) download with a published checksum.")
        }
        return (asset.browser_download_url, sha)
    }

    /// Release notes carry `<!-- BEGIN SHA linux-arm64 -->hash<!-- END SHA linux-arm64 -->`.
    static func sha256(in notes: String, platform: String) -> String? {
        let pattern = "<!-- BEGIN SHA \(NSRegularExpression.escapedPattern(for: platform)) -->\\s*([0-9a-fA-F]{64})\\s*<!-- END SHA"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: notes, range: NSRange(notes.startIndex..., in: notes)),
              let r = Range(m.range(at: 1), in: notes) else { return nil }
        return notes[r].lowercased()
    }

    /// A one-time registration token, from `gh` (which holds the user's GitHub sign-in).
    static func registrationToken(for target: Target) async throws -> String {
        guard let gh = ghPath() else {
            throw VMError("Terrarium uses the GitHub CLI (gh) to get a registration token, and it isn’t installed. "
                          + "Install it (brew install gh) and run “gh auth login”, or paste a token from "
                          + "\(target.url)/settings/actions/runners/new.")
        }
        let (status, out, err) = try await Self.run(gh, ["api", "-X", "POST", target.tokenPath, "--jq", ".token"])
        let token = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0, !token.isEmpty else {
            let why = err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw VMError("Couldn’t get a runner registration token for \(target.description). "
                          + "You need admin rights there, and gh must be signed in (gh auth status). "
                          + (why.isEmpty ? "" : "gh said: \(why)"))
        }
        return token
    }

    /// gh in the usual places; GUI apps don't inherit the shell's PATH.
    static func ghPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh", "\(home)/.local/bin/gh", "/opt/local/bin/gh"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func run(_ exe: String, _ args: [String]) async throws -> (Int32, String, String) {
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try p.run()
            let o = out.fileHandleForReading.readDataToEndOfFile()
            let e = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
        }.value
    }

    // MARK: First boot (in the guest)

    static let scriptPath = "/usr/local/lib/terrarium/setup-runner.sh"
    static let logPath = "/var/log/terrarium-runner.log"

    /// The script cloud-init runs once per instance, as root.
    static func script(_ s: Setup, user: String) -> String {
        func q(_ v: String) -> String { "'" + v.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return """
        #!/bin/bash
        # Written by Terrarium: registers this machine as a GitHub Actions runner.
        set -euo pipefail
        exec >>\(logPath) 2>&1
        echo "== $(date -Is) setting up the GitHub Actions runner"
        retry() { for i in 1 2 3 4 5; do "$@" && return 0; echo "failed (try $i): $*"; sleep 20; done; return 1; }
        # The network can lag the first boot a little.
        retry curl -fsS -o /dev/null https://github.com
        U=\(q(user))
        usermod -aG docker "$U" || true
        D="/home/$U/actions-runner"
        if [ -f "$D/.runner" ]; then
          # A copy of another runner machine: don't run under the original's identity.
          echo "found an existing registration (this machine is a copy): removing it locally"
          (cd "$D" && ./svc.sh stop && ./svc.sh uninstall) || true
          rm -f "$D/.runner" "$D/.credentials" "$D/.credentials_rsaparams"
        fi
        mkdir -p "$D"
        cd "$D"
        if [ ! -x ./config.sh ]; then
          retry curl -fsSL -o runner.tar.gz \(q(s.tarball.absoluteString))
          echo \(q(s.sha256 + "  runner.tar.gz")) | sha256sum -c -
          tar xzf runner.tar.gz
          rm runner.tar.gz
        fi
        chown -R "$U:$U" "$D"
        retry ./bin/installdependencies.sh
        sudo -u "$U" ./config.sh --unattended --replace --url \(q(s.url)) --token \(q(s.token)) \\
          --name \(q(s.name)) --labels \(q(s.labels.joined(separator: ",")))
        ./svc.sh install "$U"
        ./svc.sh start
        echo "== runner registered and started"

        """
    }
}
