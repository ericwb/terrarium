import Foundation
import AppKit
import Compression
import CryptoKit

// Ready-made Linux: official cloud images, set up by cloud-init on first boot.
//
// The wizard writes seed.iso (a NoCloud "cidata" disc with the user, password
// hash and SSH keys) into the new bundle. On first start the VM session
// downloads the image into ~/Library/Caches/Terrarium/Images (shared by every
// machine made from it), turns it into the bundle's raw disk.img, grows it to
// the chosen size, and boots. cloud-init then creates the user and expands the
// root partition. seed.iso stays attached so cloud-init keeps recognising the
// machine as already set up.

struct CloudImage: Identifiable, Hashable {
    enum Format: Hashable {
        case qcow2               // converted to raw
        case tarXZ(entry: String) // a raw disk inside a .tar.xz
    }
    /// Distribution families differ in admin group, shell, init system and packages.
    enum Family: Hashable { case debian, redhat, suse, alpine, arch }
    /// Where the image comes from.
    enum Source: Hashable {
        /// arm64 is nil for images published for Intel only.
        case fixed(arm64: URL?, x86_64: URL)
        /// Fedora: newest release under /releases/, newest Generic cloud image in it.
        case fedoraLatest
    }
    /// Where the distribution publishes the image's checksum.
    enum Checksums: Hashable {
        case list(String)      // a sums file in the image's folder: SHA256SUMS, CHECKSUM…
        case beside(String)    // a file next to the image: <image>.sha256
        case fedoraRelease     // the release's *-CHECKSUM file in the image's folder
    }
    let id: String
    let name: String           // "Ubuntu 26.04 LTS"
    let shortName: String      // machine name default
    let detail: String         // version line on the wizard's card
    let family: Family
    let downloadMB: Int        // approximate, for the wizard
    let format: Format
    let source: Source
    let checksums: Checksums
    /// What the first boot sets up besides the account.
    enum Role: Hashable { case plain, githubRunner }
    var role: Role = .plain

    private static func fixed(_ arm: String?, _ x86: String) -> Source {
        .fixed(arm64: arm.map { URL(string: $0)! }, x86_64: URL(string: x86)!)
    }

    /// Whether this Mac can run the image (some are published for Intel only).
    var isAvailable: Bool {
        if case let .fixed(arm, _) = source, Host.isAppleSilicon { return arm != nil }
        return true
    }

    static let catalog: [CloudImage] = [
        CloudImage(id: "ubuntu-26.04", name: "Ubuntu 26.04 LTS", shortName: "Ubuntu 26.04", detail: "26.04 LTS",
                   family: .debian, downloadMB: 900, format: .qcow2,
                   source: fixed("https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-arm64.img",
                                 "https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img"),
                   checksums: .list("SHA256SUMS")),
        CloudImage(id: "ubuntu-24.04", name: "Ubuntu 24.04 LTS", shortName: "Ubuntu 24.04", detail: "24.04 LTS",
                   family: .debian, downloadMB: 600, format: .qcow2,
                   source: fixed("https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img",
                                 "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"),
                   checksums: .list("SHA256SUMS")),
        CloudImage(id: "debian-13", name: "Debian 13 (trixie)", shortName: "Debian 13", detail: "13 (trixie)",
                   family: .debian, downloadMB: 300, format: .tarXZ(entry: "disk.raw"),
                   source: fixed("https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-arm64.tar.xz",
                                 "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.tar.xz"),
                   checksums: .list("SHA512SUMS")),
        CloudImage(id: "fedora", name: "Fedora Cloud (latest)", shortName: "Fedora", detail: "Latest release",
                   family: .redhat, downloadMB: 570, format: .qcow2, source: .fedoraLatest,
                   checksums: .fedoraRelease),
        CloudImage(id: "almalinux-10", name: "AlmaLinux 10", shortName: "AlmaLinux 10", detail: "10",
                   family: .redhat, downloadMB: 450, format: .qcow2,
                   source: fixed("https://repo.almalinux.org/almalinux/10/cloud/aarch64/images/AlmaLinux-10-GenericCloud-latest.aarch64.qcow2",
                                 "https://repo.almalinux.org/almalinux/10/cloud/x86_64/images/AlmaLinux-10-GenericCloud-latest.x86_64.qcow2"),
                   checksums: .list("CHECKSUM")),
        CloudImage(id: "rocky-10", name: "Rocky Linux 10", shortName: "Rocky Linux 10", detail: "10",
                   family: .redhat, downloadMB: 470, format: .qcow2,
                   source: fixed("https://dl.rockylinux.org/pub/rocky/10/images/aarch64/Rocky-10-GenericCloud-Base.latest.aarch64.qcow2",
                                 "https://dl.rockylinux.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base.latest.x86_64.qcow2"),
                   checksums: .list("CHECKSUM")),
        CloudImage(id: "centos-stream-10", name: "CentOS Stream 10", shortName: "CentOS Stream 10", detail: "Stream 10",
                   family: .redhat, downloadMB: 900, format: .qcow2,
                   source: fixed("https://cloud.centos.org/centos/10-stream/aarch64/images/CentOS-Stream-GenericCloud-10-latest.aarch64.qcow2",
                                 "https://cloud.centos.org/centos/10-stream/x86_64/images/CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2"),
                   checksums: .list("CHECKSUM")),
        CloudImage(id: "opensuse-tumbleweed", name: "openSUSE Tumbleweed", shortName: "openSUSE Tumbleweed", detail: "Tumbleweed",
                   family: .suse, downloadMB: 290, format: .qcow2,
                   source: fixed("https://download.opensuse.org/ports/aarch64/tumbleweed/appliances/openSUSE-Tumbleweed-Minimal-VM.aarch64-Cloud.qcow2",
                                 "https://download.opensuse.org/tumbleweed/appliances/openSUSE-Tumbleweed-Minimal-VM.x86_64-Cloud.qcow2"),
                   checksums: .beside(".sha256")),
        CloudImage(id: "alpine-3.25", name: "Alpine 3.25", shortName: "Alpine 3.25", detail: "3.25",
                   family: .alpine, downloadMB: 200, format: .qcow2,
                   source: fixed("https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/cloud/alpine-3.25.0-aarch64-cloudinit-r0.qcow2",
                                 "https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/cloud/alpine-3.25.0-x86_64-cloudinit-r0.qcow2"),
                   checksums: .beside(".sha512")),
        CloudImage(id: "arch", name: "Arch Linux (latest)", shortName: "Arch Linux", detail: "Latest",
                   family: .arch, downloadMB: 550, format: .qcow2,
                   source: fixed(nil,   // Arch publishes x86_64 only
                                 "https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2"),
                   checksums: .beside(".SHA256")),
        CloudImage(id: "github-runner-ubuntu-24.04", name: "GitHub Actions runner (Ubuntu 24.04)", shortName: "GitHub Runner",
                   detail: "Ubuntu 24.04", family: .debian, downloadMB: 600, format: .qcow2,
                   // The same image as Ubuntu 24.04, so they share one download.
                   source: fixed("https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img",
                                 "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"),
                   checksums: .list("SHA256SUMS"), role: .githubRunner),
    ]

    /// The catalog entries this Mac can run, in the order the wizard shows them.
    static var available: [CloudImage] { catalog.filter(\.isAvailable) }

    /// One image per distribution (its newest version), for the wizard's cards.
    static var distributions: [CloudImage] {
        var seen: Set<String> = []
        return available.filter { seen.insert($0.title).inserted }
    }

    /// Every version of this distribution, newest first (including this one).
    var versions: [CloudImage] { Self.available.filter { $0.title == title } }

    /// The name on the wizard's card, above `detail`.
    var title: String { role == .githubRunner ? shortName : DistroBrand.matching(id)?.name ?? name }

    private var fixedURL: URL? {
        if case let .fixed(arm, x86) = source { return Host.isAppleSilicon ? arm : x86 }
        return nil
    }

    /// The download URL. Fedora's file name changes with every release, so it's
    /// looked up from the mirror's directory listings.
    func resolveURL() async throws -> URL {
        if let fixedURL { return fixedURL }
        guard isAvailable else { throw VMError("\(name) is published for Intel Macs only.") }
        let arch = Host.isAppleSilicon ? "aarch64" : "x86_64"
        let releases = URL(string: "https://download.fedoraproject.org/pub/fedora/linux/releases/")!
        let versions = try await Self.listing(releases, #"href="(\d+)/""#).compactMap(Int.init).sorted()
        for v in versions.reversed() {   // newest release that has cloud images for this Mac
            let dir = releases.appendingPathComponent("\(v)/Cloud/\(arch)/images/")
            let files = (try? await Self.listing(dir, #"href="\.?/?(Fedora-Cloud-Base-Generic-[^"/]+\.qcow2)""#)) ?? []
            if let newest = files.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }).last {
                return dir.appendingPathComponent(newest)
            }
        }
        throw VMError("Couldn’t find a Fedora Cloud image for \(arch).")
    }

    private static func listing(_ url: URL, _ pattern: String) async throws -> [String] {
        let (data, _) = try await URLSession.shared.data(from: url)
        let html = String(decoding: data, as: UTF8.self)
        let re = try NSRegularExpression(pattern: pattern)
        return re.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap {
            Range($0.range(at: 1), in: html).map { String(html[$0]) }
        }
    }

    // MARK: Checksums

    /// The digest (hex) the distribution publishes for the image at `url`.
    func publishedDigest(for url: URL) async throws -> String {
        let dir = url.deletingLastPathComponent()
        let sumsURL: URL
        switch checksums {
        case .list(let name): sumsURL = dir.appendingPathComponent(name)
        case .beside(let suffix): sumsURL = URL(string: url.absoluteString + suffix)!
        case .fedoraRelease:
            guard let name = try await Self.listing(dir, #"href="\.?/?(Fedora-Cloud-[^"/]+-CHECKSUM)""#).first else {
                throw VMError("Couldn’t find \(name)’s published checksum for \(url.lastPathComponent).")
            }
            sumsURL = dir.appendingPathComponent(name)
        }
        let (data, response) = try await URLSession.shared.data(from: sumsURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let digest = Self.digest(in: String(decoding: data, as: UTF8.self), for: url.lastPathComponent) else {
            throw VMError("Couldn’t find \(name)’s published checksum for \(url.lastPathComponent) (\(sumsURL.absoluteString)).")
        }
        return digest
    }

    /// Finds `file`'s digest in a checksum file: "HASH  file", "HASH *file",
    /// "SHA256 (file) = HASH", or a lone hash. Comments and PGP armor are skipped.
    static func digest(in text: String, for file: String) -> String? {
        func isDigest<S: StringProtocol>(_ h: S) -> Bool {
            (h.count == 64 || h.count == 128) && h.allSatisfy(\.isHexDigit)
        }
        var lone: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("-----") { continue }
            if let open = line.firstIndex(of: "("), let close = line.range(of: ") = ") {
                let name = line[line.index(after: open)..<close.lowerBound]
                let hash = line[close.upperBound...].trimmingCharacters(in: .whitespaces)
                if name == file, isDigest(hash) { return hash.lowercased() }
                continue
            }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if parts.count == 2, isDigest(parts[0]) {
                var name = parts[1].trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("*") { name.removeFirst() }
                if name.hasPrefix("./") { name.removeFirst(2) }
                if name == file { return parts[0].lowercased() }
            } else if parts.count == 1, isDigest(parts[0]) {
                lone.append(parts[0].lowercased())
            }
        }
        return lone.count == 1 ? lone[0] : nil
    }

    /// SHA-256 or SHA-512 (by the expected digest's length) of a file, in hex.
    static func digest(of file: URL, like expected: String) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        func run<H: HashFunction>(_ hasher: inout H) throws -> String {
            while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        if expected.count == 128 { var s = SHA512(); return try run(&s) }
        var s = SHA256(); return try run(&s)
    }

    /// An already-downloaded copy of this image, if any.
    var cachedFile: URL? {
        guard isAvailable else { return nil }
        let fm = FileManager.default
        if let fixedURL {
            let f = Self.cacheDirectory.appendingPathComponent(fixedURL.lastPathComponent)
            return fm.fileExists(atPath: f.path) ? f : nil
        }
        let arch = Host.isAppleSilicon ? "aarch64" : "x86_64"
        let names = ((try? fm.contentsOfDirectory(atPath: Self.cacheDirectory.path)) ?? [])
            .filter { $0.hasPrefix("Fedora-Cloud-Base-Generic-") && $0.hasSuffix(".\(arch).qcow2") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.last.map { Self.cacheDirectory.appendingPathComponent($0) }
    }
    var isCached: Bool { cachedFile != nil }

    static func named(_ id: String?) -> CloudImage? { catalog.first { $0.id == id } }

    static var cacheDirectory: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Terrarium/Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    /// Writes the downloaded `file` as a raw disk at `disk`, sized to at least `sizeBytes`.
    func makeDisk(from file: URL, at disk: URL, sizeBytes: UInt64) throws {
        let fm = FileManager.default
        let tmp = disk.deletingLastPathComponent().appendingPathComponent(".disk-preparing")
        try? fm.removeItem(at: tmp)
        switch format {
        case .qcow2:
            try QCOW2.convert(file, toRaw: tmp)
        case .tarXZ(let entry):
            try Self.extractSparse(file, entry: entry, to: tmp)
        }
        let h = try FileHandle(forWritingTo: tmp)
        let have = try h.seekToEnd()
        if sizeBytes > have { try h.truncate(atOffset: sizeBytes) }
        try h.close()
        try? fm.removeItem(at: disk)
        try fm.moveItem(at: tmp, to: disk)
    }
}

extension CloudImage {
    /// Streams one file out of a .tar.xz with the system tar, writing only the
    /// non-zero blocks so the raw disk stays sparse on APFS.
    static func extractSparse(_ archive: URL, entry: String, to dst: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xJOf", archive.path, entry]
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        try p.run()

        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let out = try FileHandle(forWritingTo: dst)
        defer { try? out.close() }
        let reader = outPipe.fileHandleForReading
        let block = 1 << 20
        var offset: UInt64 = 0
        var pending = Data()
        func flush(_ chunk: Data) throws {
            if !chunk.allSatisfy({ $0 == 0 }) {
                try out.seek(toOffset: offset)
                try out.write(contentsOf: chunk)
            }
            offset += UInt64(chunk.count)
        }
        while true {
            let d = reader.availableData
            if d.isEmpty { break }
            pending.append(d)
            while pending.count >= block {
                try flush(pending.prefix(block))
                pending.removeFirst(block)
            }
        }
        if !pending.isEmpty { try flush(pending) }
        try out.truncate(atOffset: offset)
        p.waitUntilExit()
        guard p.terminationStatus == 0, offset > 0 else {
            let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw VMError("Couldn’t unpack \(archive.lastPathComponent): \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

// MARK: - cloud-init seed

struct CloudInit {
    var family: CloudImage.Family = .debian
    var user: String
    var password: String
    var hostname: String
    var instanceID: String
    var sshKeys: [String] = CloudInit.hostSSHKeys()
    var mountShared = true
    /// Set for a ready-made GitHub Actions runner.
    var runner: GitHubRunner.Setup?
    /// Set to install a desktop: the setup script (see Desktop.script).
    var desktopScript: String?

    /// The public keys in ~/.ssh, so `ssh user@<ip>` works right away.
    static func hostSSHKeys() -> [String] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".pub") }.sorted().compactMap {
            (try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { $0.hasPrefix("ssh-") || $0.hasPrefix("ecdsa-") || $0.hasPrefix("sk-") }
    }

    /// A Linux user name derived from the Mac's: lower case, letters/digits/-/_.
    static func defaultUser() -> String {
        let s = NSUserName().lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return s.first?.isLetter == true ? String(s.prefix(32)) : "user"
    }

    /// The account a seed disc creates. ISO 9660 stores files as they are, so the
    /// text can be searched for.
    static func user(inSeed seed: URL) -> String? {
        guard let data = try? Data(contentsOf: seed),
              let start = data.range(of: Data("\n  - name: '".utf8)),
              let end = data[start.upperBound...].firstIndex(of: UInt8(ascii: "'")),
              let user = String(data: data[start.upperBound..<end], encoding: .utf8), isValidUser(user) else { return nil }
        return user
    }

    static func isValidUser(_ u: String) -> Bool {
        u.range(of: #"^[a-z_][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil
            && !["root", "daemon", "bin", "sys", "nobody", "ubuntu", "debian"].contains(u)
    }

    /// "Ubuntu 26.04" → "ubuntu-26-04"
    static func hostname(for name: String) -> String {
        let s = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let h = String(s).split(separator: "-").joined(separator: "-")
        return h.isEmpty ? "terrarium" : String(h.prefix(63))
    }

    func userData() -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        let groups = family == .debian ? "[adm, sudo]" : "[adm, wheel]"
        let shell = family == .alpine ? "/bin/ash" : "/bin/bash"
        var y = """
        #cloud-config
        hostname: \(q(hostname))
        timezone: \(q(TimeZone.current.identifier))
        ssh_pwauth: false
        users:
          - name: \(q(user))
            gecos: \(q(NSFullUserName()))
            groups: \(groups)
            shell: \(shell)
            sudo: 'ALL=(ALL) ALL'
            lock_passwd: false
            passwd: \(q(SHA512Crypt.hash(password)))

        """
        if !sshKeys.isEmpty {
            y += "    ssh_authorized_keys:\n" + sshKeys.map { "      - \(q($0))\n" }.joined()
        }
        switch family {
        case .alpine:
            // The cloud image ships doas, not sudo; tzdata lets the time zone apply.
            // It also lacks the helper that prints SSH key fingerprints, which
            // would otherwise mark setup as failed.
            y += "packages: [sudo, tzdata]\nssh:\n  emit_keys_to_console: false\n"
        default:
            break
        }
        // Ubuntu's own first-boot updates hold the dpkg lock for a while, and apt
        // fails at once instead of waiting: make every apt wait for it.
        var files = ""
        if family == .debian, runner != nil || desktopScript != nil {
            files += "  - path: /etc/apt/apt.conf.d/90terrarium-lock-timeout\n    content: |\n"
            files += "      DPkg::Lock::Timeout \"600\";\n"
        }
        if family == .suse {
            // openSUSE's sudo asks for root's password by default; use the user's own.
            files += "  - path: /etc/sudoers.d/90-terrarium\n    permissions: '0440'\n    content: |\n"
            files += "      Defaults:\(user) !targetpw, !rootpw, !runaspw\n"
        }
        func addScript(_ path: String, _ text: String, mode: String = "0700") {
            files += "  - path: \(path)\n    permissions: '\(mode)'\n    content: |\n"
            files += text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? "\n" : "      \($0)\n" }.joined()
        }
        if let desktopScript {
            addScript(Desktop.scriptPath, desktopScript)
            addScript(Desktop.unitPath, Desktop.unit, mode: "0644")
        }
        if let runner {
            // Tools most workflows expect, then the runner itself (see GitHubRunner.script).
            y += "package_update: true\npackages: [git, curl, jq, unzip, build-essential, docker.io]\n"
            addScript(GitHubRunner.scriptPath, GitHubRunner.script(runner, user: user))
        }
        if !files.isEmpty { y += "write_files:\n" + files }
        var cmds = ["[mkdir, -p, /mnt/terrarium]"]
        if mountShared {
            // Terrarium's shared folders (Settings ▸ Sharing). systemd mounts on first
            // access, so a boot with nothing shared stays clean and folders added later work.
            if family == .alpine {
                cmds += [#"[sh, -c, "grep -q '^terrarium ' /etc/fstab || echo 'terrarium /mnt/terrarium virtiofs defaults,nofail 0 0' >> /etc/fstab"]"#,
                         #"[sh, -c, "mount /mnt/terrarium 2>/dev/null || true"]"#]
            } else {
                cmds += [#"[sh, -c, "grep -q '^terrarium ' /etc/fstab || echo 'terrarium /mnt/terrarium virtiofs defaults,nofail,x-systemd.automount,x-systemd.mount-timeout=5 0 0' >> /etc/fstab"]"#,
                         "[systemctl, daemon-reload]",
                         "[systemctl, restart, remote-fs.target, local-fs.target]"]
            }
        }
        if runner != nil { cmds.append("[bash, \(GitHubRunner.scriptPath)]") }
        if desktopScript != nil {
            cmds += ["[systemctl, daemon-reload]", "[systemctl, enable, --now, --no-block, terrarium-desktop.service]"]
        }
        if mountShared || runner != nil || desktopScript != nil {
            y += "runcmd:\n" + cmds.map { "  - \($0)\n" }.joined()
        }
        return y
    }

    func metaData() -> String { "instance-id: \(instanceID)\nlocal-hostname: \(hostname)\n" }

    /// DHCP on the virtual NIC, identified by its MAC address: systemd-networkd
    /// otherwise sends a machine-id DUID, and Terrarium finds a guest's IP
    /// address by MAC in the Mac's DHCP leases.
    func networkConfig() -> String? {
        // Alpine names the card eth0 and its ifupdown renderer can't take a name
        // pattern; its default DHCP (udhcpc) already identifies itself by MAC.
        if family == .alpine { return nil }
        // Arch's image boots with net.ifnames=0, so its card is eth0.
        let names = family == .arch ? "eth*" : "en*"
        return """
        version: 2
        ethernets:
          primary:
            match:
              name: "\(names)"
            dhcp4: true
            dhcp6: true
            dhcp-identifier: mac

        """
    }

    /// Writes an ISO 9660 disc labelled "cidata", which cloud-init's NoCloud source reads.
    func writeSeed(to iso: URL) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("terrarium-seed-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try userData().write(to: dir.appendingPathComponent("user-data"), atomically: true, encoding: .utf8)
        try metaData().write(to: dir.appendingPathComponent("meta-data"), atomically: true, encoding: .utf8)
        if let net = networkConfig() {
            try net.write(to: dir.appendingPathComponent("network-config"), atomically: true, encoding: .utf8)
        }
        try Self.makeSeedImage(from: dir, at: iso)
    }

    private static func makeSeedImage(from dir: URL, at iso: URL) throws {
        try? FileManager.default.removeItem(at: iso)
        try run("/usr/bin/hdiutil", ["makehybrid", "-quiet", "-iso", "-joliet", "-default-volume-name", "cidata",
                                     "-o", iso.path, dir.path])
    }

    /// Gives an existing seed a new instance ID and hostname, keeping the account,
    /// keys and network settings. cloud-init then treats the machine as new on its
    /// next boot (new SSH host keys, the new hostname). Used for Finder copies.
    static func renewSeed(_ iso: URL, instanceID: String, hostname: String) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("terrarium-seed-\(UUID().uuidString)")
        let mount = work.appendingPathComponent("mnt"), dir = work.appendingPathComponent("seed")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        try run("/usr/bin/hdiutil", ["attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", mount.path, iso.path])
        do {
            for name in try fm.contentsOfDirectory(atPath: mount.path) where !name.hasPrefix(".") {
                try fm.copyItem(at: mount.appendingPathComponent(name), to: dir.appendingPathComponent(name))
            }
        } catch {
            _ = try? run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path])
            throw error
        }
        try run("/usr/bin/hdiutil", ["detach", "-quiet", mount.path])
        let userData = dir.appendingPathComponent("user-data")
        var text = try String(contentsOf: userData, encoding: .utf8)
        let quoted = "'" + hostname.replacingOccurrences(of: "'", with: "''") + "'"
        text = text.replacingOccurrences(of: #"(?m)^hostname: .*$"#, with: "hostname: \(quoted)", options: .regularExpression)
        try text.write(to: userData, atomically: true, encoding: .utf8)
        try "instance-id: \(instanceID)\nlocal-hostname: \(hostname)\n"
            .write(to: dir.appendingPathComponent("meta-data"), atomically: true, encoding: .utf8)
        // Built beside the old seed, then swapped in, so a failure leaves it intact.
        let fresh = iso.deletingLastPathComponent().appendingPathComponent(".seed-\(UUID().uuidString).iso")
        try makeSeedImage(from: dir, at: fresh)
        _ = try fm.replaceItemAt(iso, withItemAt: fresh)
    }
}

@discardableResult
private func run(_ tool: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let err = Pipe()
    p.standardError = err
    p.standardOutput = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard p.terminationStatus == 0 else {
        throw VMError("\((tool as NSString).lastPathComponent) failed: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return msg
}

// MARK: - SHA-512 crypt ($6$), as /etc/shadow expects

enum SHA512Crypt {
    private static let alphabet = Array("./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

    static func hash(_ password: String, salt: String? = nil, rounds: Int = 5000) -> String {
        let saltStr = salt ?? String((0..<16).map { _ in alphabet[Int.random(in: 0..<64)] })
        let p = Array(password.utf8), s = Array(saltStr.utf8.prefix(16))
        func sha(_ parts: [[UInt8]]) -> [UInt8] {
            var h = SHA512(); for x in parts { h.update(data: x) }; return Array(h.finalize())
        }
        let b = sha([p, s, p])
        var a = SHA512(); a.update(data: p); a.update(data: s)
        var n = p.count
        while n > 64 { a.update(data: b); n -= 64 }
        a.update(data: Array(b[0..<n]))
        n = p.count
        while n > 0 { a.update(data: (n & 1) != 0 ? b : p); n >>= 1 }
        var ad = Array(a.finalize())

        var dp = SHA512(); for _ in 0..<p.count { dp.update(data: p) }
        let dpd = Array(dp.finalize())
        let pBytes = (0..<p.count).map { dpd[$0 % 64] }
        var ds = SHA512(); for _ in 0..<(16 + Int(ad[0])) { ds.update(data: s) }
        let dsd = Array(ds.finalize())
        let sBytes = (0..<s.count).map { dsd[$0 % 64] }

        for i in 0..<rounds {
            var c = SHA512()
            c.update(data: (i & 1) != 0 ? pBytes : ad)
            if i % 3 != 0 { c.update(data: sBytes) }
            if i % 7 != 0 { c.update(data: pBytes) }
            c.update(data: (i & 1) != 0 ? ad : pBytes)
            ad = Array(c.finalize())
        }

        var out = ""
        func b64(_ b2: UInt8, _ b1: UInt8, _ b0: UInt8, _ count: Int) {
            var w = (UInt32(b2) << 16) | (UInt32(b1) << 8) | UInt32(b0)
            for _ in 0..<count { out.append(alphabet[Int(w & 0x3f)]); w >>= 6 }
        }
        let order: [(Int, Int, Int)] = [(0,21,42),(22,43,1),(44,2,23),(3,24,45),(25,46,4),(47,5,26),(6,27,48),
                                        (28,49,7),(50,8,29),(9,30,51),(31,52,10),(53,11,32),(12,33,54),(34,55,13),
                                        (56,14,35),(15,36,57),(37,58,16),(59,17,38),(18,39,60),(40,61,19),(62,20,41)]
        for (x, y, z) in order { b64(ad[x], ad[y], ad[z], 4) }
        b64(0, 0, ad[63], 2)
        let roundsPart = rounds == 5000 ? "" : "rounds=\(rounds)$"
        return "$6$\(roundsPart)\(String(decoding: s, as: UTF8.self))$\(out)"
    }
}

// MARK: - qcow2 → raw

/// Converts QEMU qcow2 images (v2/v3, zlib-compressed clusters, as distributions
/// publish them) to a sparse raw disk, which Virtualization.framework boots.
enum QCOW2 {
    struct Error: LocalizedError {
        let message: String
        var errorDescription: String? { "Can’t read this disk image: \(message)" }
    }

    static func convert(_ src: URL, toRaw dst: URL) throws {
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            try input.seek(toOffset: offset)
            guard let d = try input.read(upToCount: count), d.count == count else { throw Error(message: "truncated file") }
            return d
        }
        func be<T: FixedWidthInteger>(_ d: Data, _ at: Int, _: T.Type) -> T {
            d.subdata(in: at..<at + MemoryLayout<T>.size).reduce(T(0)) { ($0 << 8) | T($1) }
        }

        let h = try read(0, 112)
        guard be(h, 0, UInt32.self) == 0x514649FB else { throw Error(message: "not a qcow2 file") }
        let version = be(h, 4, UInt32.self)
        guard version == 2 || version == 3 else { throw Error(message: "qcow2 version \(version)") }
        guard be(h, 8, UInt64.self) == 0 else { throw Error(message: "it depends on a backing file") }
        let clusterBits = Int(be(h, 20, UInt32.self))
        let size = be(h, 24, UInt64.self)
        guard be(h, 32, UInt32.self) == 0 else { throw Error(message: "it is encrypted") }
        let l1Size = Int(be(h, 36, UInt32.self))
        let l1Offset = be(h, 40, UInt64.self)
        if version == 3 {
            let incompatible = be(h, 72, UInt64.self)
            let headerLength = be(h, 100, UInt32.self)
            if incompatible & (1 << 3) != 0, headerLength > 104, h[104] != 0 {
                throw Error(message: "zstd compression isn’t supported")
            }
            if incompatible & ~UInt64(1 << 3) & ~UInt64(1) != 0 { throw Error(message: "unsupported features \(incompatible)") }
        }
        let cluster = 1 << clusterBits
        let l2Entries = cluster / 8
        let offsetMask: UInt64 = 0x00ff_ffff_ffff_fe00

        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let out = try FileHandle(forWritingTo: dst)
        defer { try? out.close() }
        try out.truncate(atOffset: size)   // sparse: unwritten clusters read as zeros

        let l1 = try read(l1Offset, l1Size * 8)
        let x = 62 - (clusterBits - 8)
        for i in 0..<l1Size {
            let l2Offset = be(l1, i * 8, UInt64.self) & offsetMask
            guard l2Offset != 0 else { continue }
            let l2 = try read(l2Offset, cluster)
            for j in 0..<l2Entries {
                let e = be(l2, j * 8, UInt64.self)
                let guestOffset = (UInt64(i) * UInt64(l2Entries) + UInt64(j)) << clusterBits
                guard guestOffset < size else { break }
                var data: Data
                if e & (1 << 62) != 0 {
                    // Compressed: raw deflate of one cluster.
                    let hostOffset = e & ((1 << UInt64(x)) - 1)
                    let sectors = ((e >> UInt64(x)) & ((1 << UInt64(clusterBits - 8)) - 1)) + 1
                    let length = Int(sectors * 512 - (hostOffset & 511))
                    let fileEnd = try input.seekToEnd()
                    let compressed = try read(hostOffset, Int(min(UInt64(length), fileEnd - hostOffset)))
                    data = try inflate(compressed, size: cluster)
                } else {
                    if e & 1 != 0 { continue }                     // reads as zeros
                    let hostOffset = e & offsetMask
                    guard hostOffset != 0 else { continue }       // unallocated
                    data = try read(hostOffset, cluster)
                }
                let n = Int(min(UInt64(cluster), size - guestOffset))
                if n < data.count { data = data.prefix(n) }
                if data.allSatisfy({ $0 == 0 }) { continue }     // keep it sparse
                try out.seek(toOffset: guestOffset)
                try out.write(contentsOf: data)
            }
        }
    }

    private static func inflate(_ input: Data, size: Int) throws -> Data {
        var output = Data(count: size)
        let n = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, input.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { throw Error(message: "a compressed cluster is damaged") }
        if n < size { output.replaceSubrange(n..<size, with: Data(count: size - n)) }
        return output
    }
}

// MARK: - Distribution brands

/// A Linux distribution's logo and signature color, shown on the progress
/// screen and the Dock/Finder placeholder. Logos are Simple Icons SVGs
/// (assets/logos), rendered to Resources/Logos by scripts/make-logos.swift.
struct DistroBrand: Equatable {
    let name: String       // "Fedora"
    let logo: String       // file name in Resources/Logos, without .png
    let red: Double, green: Double, blue: Double

    private static let all: [(keys: [String], brand: DistroBrand)] = [
        // First: "github-runner-ubuntu-24.04" is a runner, not plain Ubuntu.
        (["github"], DistroBrand(name: "GitHub Actions runner", logo: "githubactions", red: 0.13, green: 0.53, blue: 1.0)),
        (["ubuntu"], DistroBrand(name: "Ubuntu", logo: "ubuntu", red: 0.91, green: 0.33, blue: 0.13)),
        (["debian"], DistroBrand(name: "Debian", logo: "debian", red: 0.66, green: 0.11, blue: 0.20)),
        (["fedora"], DistroBrand(name: "Fedora", logo: "fedora", red: 0.32, green: 0.64, blue: 0.85)),
        (["almalinux", "alma"], DistroBrand(name: "AlmaLinux", logo: "almalinux", red: 0.06, green: 0.26, blue: 0.40)),
        (["rocky"], DistroBrand(name: "Rocky Linux", logo: "rockylinux", red: 0.06, green: 0.73, blue: 0.51)),
        (["centos"], DistroBrand(name: "CentOS", logo: "centos", red: 0.15, green: 0.15, blue: 0.47)),
        (["opensuse", "suse"], DistroBrand(name: "openSUSE", logo: "opensuse", red: 0.45, green: 0.73, blue: 0.15)),
        (["alpine"], DistroBrand(name: "Alpine Linux", logo: "alpinelinux", red: 0.05, green: 0.35, blue: 0.50)),
        (["arch"], DistroBrand(name: "Arch Linux", logo: "archlinux", red: 0.09, green: 0.58, blue: 0.82)),
        (["kali"], DistroBrand(name: "Kali Linux", logo: "kalilinux", red: 0.33, green: 0.49, blue: 0.58)),
        (["linuxmint", "mint"], DistroBrand(name: "Linux Mint", logo: "linuxmint", red: 0.53, green: 0.75, blue: 0.26)),
    ]

    var color: NSColor { NSColor(calibratedRed: red, green: green, blue: blue, alpha: 1) }

    /// Where the logo PNGs live; the app bundle unless a test points elsewhere.
    nonisolated(unsafe) static var logoDirectory: URL? = Bundle.main.resourceURL?.appendingPathComponent("Logos")

    /// The logo as a template image (draw it tinted).
    var logoImage: NSImage? { Self.logoImage(named: logo) }

    nonisolated(unsafe) private static let logos = NSCache<NSURL, NSImage>()

    /// Any logo in Resources/Logos as a template image.
    static func logoImage(named name: String) -> NSImage? {
        guard let url = logoDirectory?.appendingPathComponent("\(name).png") else { return nil }
        if let cached = logos.object(forKey: url as NSURL) { return cached }
        guard let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        logos.setObject(img, forKey: url as NSURL)
        return img
    }

    /// The brand named in `text` (a catalog id, an ISO file name…). Matches the
    /// start of a word, so "archlinux-…" counts as Arch but "…-aarch64.iso" doesn't.
    static func matching(_ text: String) -> DistroBrand? {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return all.first { entry in entry.keys.contains { key in words.contains { $0.hasPrefix(key) } } }?.brand
    }

    /// The brand of a Linux machine, from its ready-made image or installer file name.
    static func of(_ c: MachineConfig) -> DistroBrand? {
        guard c.kind == .linux else { return nil }
        if let id = c.cloudImage { return matching(id) }
        if let iso = c.installMedia { return matching((iso as NSString).lastPathComponent) }
        return nil
    }
}
