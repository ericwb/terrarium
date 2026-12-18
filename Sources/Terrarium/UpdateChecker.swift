import AppKit

/// Checks for a newer Terrarium release: automatically at launch (at most once a
/// day, unless turned off) and from Terrarium ▸ Check for Updates…. It only
/// tells you and links the download; it never installs anything itself.
///
/// The feed is a GitHub "latest release" API URL, set by TerrariumUpdateFeedURL
/// in Info.plist. While it can't be reached (for example a private repository),
/// automatic checks stay silent.
@MainActor
enum UpdateChecker {
    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let html_url: URL
        let body: String?
        let assets: [Asset]

        var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }

        /// This Mac's DMG, or the release page.
        var downloadURL: URL {
            let slug = Host.isAppleSilicon ? "apple-silicon" : "intel"
            return assets.first { $0.name.hasSuffix("-\(slug).dmg") }?.browser_download_url ?? html_url
        }
    }

    private static let autoKey = "TerrariumCheckForUpdates"
    private static let lastCheckKey = "TerrariumLastUpdateCheck"
    private static let skippedKey = "TerrariumSkippedVersion"

    static var automatic: Bool {
        get { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoKey) }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private static var isDevelopmentBuild: Bool {
        Bundle.main.object(forInfoDictionaryKey: "TerrariumDevelopmentBuild") as? Bool ?? false
    }

    private static var feedURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "TerrariumUpdateFeedURL") as? String).flatMap(URL.init(string:))
    }

    /// Whether `a` is a later version than `b`: "0.3.10" > "0.3.9", "1.0" == "1.0.0".
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            let core = v.split(separator: "-").first.map(String.init) ?? v
            return core.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// At launch: once a day, quietly. Shared by every Terrarium window's process.
    static func checkAtLaunch() {
        guard automatic, !isDevelopmentBuild else { return }
        let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 24 * 3600 else { return }
        UserDefaults.standard.set(Date(), forKey: lastCheckKey)
        Task {
            // Let the machine's window come up first.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await check(userInitiated: false)
        }
    }

    /// Terrarium ▸ Check for Updates…
    static func checkNow() {
        Task { await check(userInitiated: true) }
    }

    static func latestRelease() async throws -> Release {
        guard let feedURL else { throw VMError("No update feed is configured.") }
        var request = URLRequest(url: feedURL, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw VMError(status == 404 ? "The release feed isn’t public." : "The release feed answered \(status).")
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    private static func check(userInitiated: Bool) async {
        let release: Release
        do { release = try await latestRelease() } catch {
            Log.info("update check: \(error.localizedDescription)")
            if userInitiated {
                show(title: "Couldn’t check for updates",
                     text: "\(error.localizedDescription) You have Terrarium \(currentVersion).")
            }
            return
        }
        let current = currentVersion
        guard isNewer(release.version, than: current) else {
            Log.info("update check: \(current) is current (latest \(release.version))")
            if userInitiated { show(title: "Terrarium is up to date", text: "Version \(current) is the latest.") }
            return
        }
        if !userInitiated, UserDefaults.standard.string(forKey: skippedKey) == release.version { return }
        Log.info("update check: \(release.version) available (have \(current))")
        offer(release, current: current, userInitiated: userInitiated)
    }

    private static func offer(_ release: Release, current: String, userInitiated: Bool) {
        let alert = NSAlert()
        alert.messageText = "Terrarium \(release.version) is available"
        var text = "You have \(current)."
        let notes = plainText(release.body ?? "")
        if !notes.isEmpty {
            text += "\n\n" + (notes.count > 500 ? String(notes.prefix(500)) + "…" : notes)
        }
        alert.informativeText = text
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Remind Me Later")
        if !userInitiated { alert.addButton(withTitle: "Skip This Version") }
        alert.showsSuppressionButton = !userInitiated
        alert.suppressionButton?.title = "Don’t check automatically"
        NSApp.activate()
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on { automatic = false }
        switch answer {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(release.downloadURL)
        case .alertThirdButtonReturn: UserDefaults.standard.set(release.version, forKey: skippedKey)
        default: break
        }
    }

    /// Release notes are Markdown; an alert shows plain text.
    nonisolated static func plainText(_ markdown: String) -> String {
        var s = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        s = s.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)   // [text](url)
        s = s.replacingOccurrences(of: #"(?m)^#{1,6}[ \t]*"#, with: "", options: .regularExpression)            // headings
        s = s.replacingOccurrences(of: #"(?m)^[ \t]*[-*][ \t]+"#, with: "• ", options: .regularExpression)          // bullets
        s = s.replacingOccurrences(of: #"\*\*|__|`"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func show(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }
}
