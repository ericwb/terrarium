import Foundation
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
    let id: String
    let name: String           // "Ubuntu 26.04 LTS"
    let shortName: String      // machine name default
    let symbol: String
    let downloadMB: Int        // approximate, for the wizard
    let format: Format
    let arm64: URL
    let x86_64: URL

    var url: URL { Host.isAppleSilicon ? arm64 : x86_64 }
    var cacheFileName: String { url.lastPathComponent }

    static let catalog: [CloudImage] = [
        CloudImage(id: "ubuntu-26.04", name: "Ubuntu 26.04 LTS", shortName: "Ubuntu 26.04", symbol: "circle.hexagongrid",
                   downloadMB: 900, format: .qcow2,
                   arm64: URL(string: "https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-arm64.img")!,
                   x86_64: URL(string: "https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img")!),
        CloudImage(id: "ubuntu-24.04", name: "Ubuntu 24.04 LTS", shortName: "Ubuntu 24.04", symbol: "circle.hexagongrid",
                   downloadMB: 600, format: .qcow2,
                   arm64: URL(string: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img")!,
                   x86_64: URL(string: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img")!),
        CloudImage(id: "debian-13", name: "Debian 13 (trixie)", shortName: "Debian 13", symbol: "hurricane",
                   downloadMB: 300, format: .tarXZ(entry: "disk.raw"),
                   arm64: URL(string: "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-arm64.tar.xz")!,
                   x86_64: URL(string: "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.tar.xz")!),
    ]

    static func named(_ id: String?) -> CloudImage? { catalog.first { $0.id == id } }

    static var cacheDirectory: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Terrarium/Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    var cachedURL: URL { Self.cacheDirectory.appendingPathComponent(cacheFileName) }
    var isCached: Bool { FileManager.default.fileExists(atPath: cachedURL.path) }

    /// Writes the image as a raw disk at `disk`, sized to at least `sizeBytes`.
    func makeDisk(at disk: URL, sizeBytes: UInt64) throws {
        let fm = FileManager.default
        let tmp = disk.deletingLastPathComponent().appendingPathComponent(".disk-preparing")
        try? fm.removeItem(at: tmp)
        switch format {
        case .qcow2:
            try QCOW2.convert(cachedURL, toRaw: tmp)
        case .tarXZ(let entry):
            try Self.extractSparse(cachedURL, entry: entry, to: tmp)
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
    var user: String
    var password: String
    var hostname: String
    var instanceID: String
    var sshKeys: [String] = CloudInit.hostSSHKeys()
    var mountShared = true

    /// The public keys in ~/.ssh, so `ssh user@<ip>` works right away.
    static func hostSSHKeys() -> [String] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".pub") }.sorted().compactMap {
            (try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { $0.hasPrefix("ssh-") || $0.hasPrefix("ecdsa-") || $0.hasPrefix("sk-") }
    }

    static func hostSSHKeyNames() -> [String] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".pub") }.sorted()
    }

    /// A Linux user name derived from the Mac's: lower case, letters/digits/-/_.
    static func defaultUser() -> String {
        let s = NSUserName().lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return s.first?.isLetter == true ? String(s.prefix(32)) : "user"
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
        var y = """
        #cloud-config
        hostname: \(q(hostname))
        timezone: \(q(TimeZone.current.identifier))
        ssh_pwauth: false
        users:
          - name: \(q(user))
            gecos: \(q(NSFullUserName()))
            groups: [adm, sudo]
            shell: /bin/bash
            sudo: 'ALL=(ALL) ALL'
            lock_passwd: false
            passwd: \(q(SHA512Crypt.hash(password)))

        """
        if !sshKeys.isEmpty {
            y += "    ssh_authorized_keys:\n" + sshKeys.map { "      - \(q($0))\n" }.joined()
        }
        if mountShared {
            // Terrarium's shared folders (Settings ▸ Sharing), mounted on first
            // access: boots cleanly with none shared, and picks up folders added later.
            y += """
            runcmd:
              - [mkdir, -p, /mnt/terrarium]
              - [sh, -c, "grep -q '^terrarium ' /etc/fstab || echo 'terrarium /mnt/terrarium virtiofs defaults,nofail,x-systemd.automount,x-systemd.mount-timeout=5 0 0' >> /etc/fstab"]
              - [systemctl, daemon-reload]
              - [systemctl, restart, remote-fs.target, local-fs.target]

            """
        }
        return y
    }

    func metaData() -> String { "instance-id: \(instanceID)\nlocal-hostname: \(hostname)\n" }

    /// DHCP on the virtual NIC, identified by its MAC address: systemd-networkd
    /// otherwise sends a machine-id DUID, and Terrarium finds a guest's IP
    /// address by MAC in the Mac's DHCP leases.
    func networkConfig() -> String {
        """
        version: 2
        ethernets:
          primary:
            match:
              name: "en*"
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
        try networkConfig().write(to: dir.appendingPathComponent("network-config"), atomically: true, encoding: .utf8)
        try? fm.removeItem(at: iso)
        try run("/usr/bin/hdiutil", ["makehybrid", "-quiet", "-iso", "-joliet", "-default-volume-name", "cidata",
                                     "-o", iso.path, dir.path])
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
