import Foundation
import UniformTypeIdentifiers

/// The kind of machine a bundle describes.
enum MachineKind: String, Codable {
    case linux
    case macOS
    case container
}

/// Contents of `config.json` inside a machine bundle.
/// Everything a machine needs lives inside its bundle, so a machine can be
/// copied, moved, renamed or trashed in Finder like any other document.
struct MachineConfig: Codable {
    var kind: MachineKind
    var id: String = UUID().uuidString
    var cpus: Int
    var memoryMiB: UInt64

    // Virtual machines
    var diskGiB: UInt64?
    /// Linux: an installer ISO attached as a USB drive until ejected.
    /// macOS: a local .ipsw to install from (nil = download the latest).
    var installMedia: String?
    var displayWidth: Int?
    var displayHeight: Int?
    /// macOS guests: display density, chosen with the size on first boot.
    var displayPPI: Int?
    var macAddress: String?
    /// "nat" (default when absent), "none", or "bridged:<interface>". See NetworkMode.
    var network: String?
    /// Host folders shared with the guest (virtiofs). Linux mounts tag "terrarium";
    /// macOS guests see them under /Volumes/My Shared Files.
    var sharedFolders: [String]?
    var rosetta: Bool?
    /// Linux: expose hardware virtualization to the guest, so it can run its own
    /// VMs (KVM, a hypervisor such as ESXi). Needs an M3 or later and macOS 15.
    var nestedVirtualization: Bool?
    /// macOS: set once the restore image has been installed.
    /// Ready-made Linux: set once the cloud image has been turned into disk.img.
    var installed: Bool?
    /// Ready-made Linux: the CloudImage catalog id this machine was made from.
    var cloudImage: String?
    /// Ready-made GitHub Actions runner: where it was registered (https://github.com/owner[/repo]).
    var githubRunner: String?
    /// Ready-made Linux with a desktop: which one (Desktop's raw value). Its setup
    /// reports progress on an extra console port, present for the machine's life.
    var desktop: String?
    /// Set once the first boot has finished installing the desktop.
    var desktopSetUp: Bool?

    // Containers
    var image: String?
    var command: [String]?
    var ports: [String]?
    var env: [String]?
    var volumes: [String]?
    /// Set when settings changed: the container is rebuilt from its image on next start.
    var needsRecreate: Bool?

    // Copy detection: where this bundle was last opened, and its folder's file ID
    // there. A Finder copy has a new file ID while its original still exists.
    var home: String?
    var homeFileID: String?
}

/// Every machine, VM or container, is a `Name.terra` package; `config.json`'s
/// `kind` says which.
enum TerrariumType {
    static let machine = UTType(exportedAs: "local.terrarium.machine")
    static let fileExtension = "terra"
}

enum BundleError: LocalizedError {
    case notAMachine(URL)
    var errorDescription: String? {
        switch self {
        case .notAMachine(let url): return "“\(url.lastPathComponent)” is not a Terrarium machine."
        }
    }
}

final class MachineBundle {
    let url: URL
    var config: MachineConfig
    private var lockFD: Int32 = -1

    var displayName: String { url.deletingPathExtension().lastPathComponent }

    init(url: URL) throws {
        self.url = url.standardizedFileURL
        let data: Data
        do { data = try Data(contentsOf: url.appendingPathComponent("config.json")) }
        catch { throw BundleError.notAMachine(url) }
        config = try JSONDecoder().decode(MachineConfig.self, from: data)
    }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

    var diskURL: URL { file("disk.img") }
    var stateURL: URL { file("state.vzsave") }
    var previewURL: URL { file("preview.png") }
    /// Files dragged onto the machine's window, shared with the guest as "dropped".
    var droppedURL: URL { file("dropped") }

    /// Grows the sparse disk image to `diskGiB` if it was enlarged in Settings.
    /// Only call while the machine is stopped.
    func growDiskIfNeeded() throws {
        guard config.kind != .container, let gib = config.diskGiB else { return }
        let want = gib * 1024 * 1024 * 1024
        let have = UInt64((try diskURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard want > have else { return }
        let h = try FileHandle(forWritingTo: diskURL)
        try h.truncate(atOffset: want)
        try h.close()
    }

    func save() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(config).write(to: file("config.json"), options: .atomic)
    }

    /// Creates a new machine bundle on disk.
    @discardableResult
    static func create(at url: URL, config: MachineConfig) throws -> MachineBundle {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        var config = config
        config.home = url.standardizedFileURL.path
        config.homeFileID = fileID(of: url)
        try enc.encode(config).write(to: url.appendingPathComponent("config.json"))

        if config.kind != .container, let gib = config.diskGiB {
            // Sparse raw image: only blocks the guest writes take space on APFS.
            let disk = url.appendingPathComponent("disk.img")
            fm.createFile(atPath: disk.path, contents: nil)
            let h = try FileHandle(forWritingTo: disk)
            try h.truncate(atOffset: gib * 1024 * 1024 * 1024)
            try h.close()
        }
        return try MachineBundle(url: url)
    }

    // MARK: - Copies

    /// "device:inode" of a folder: stays the same when it's renamed or moved on
    /// its volume, differs for a copy.
    static func fileID(of url: URL) -> String? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    /// A copy made in Finder carries its original's id (which names a container's
    /// runtime container) and MAC address (two VMs with one would share an IP).
    /// When this bundle is such a copy and the original still exists, gives it a
    /// new id and lets a new MAC address be generated on next start. Moves and
    /// renames keep their identity. Returns true when the identity was renewed.
    @discardableResult
    func renewIdentityIfCopied() -> Bool {
        let here = url.path, fid = Self.fileID(of: url)
        var copied = false
        if let home = config.home, let homeID = config.homeFileID, let fid, homeID != fid, home != here,
           let original = try? MachineBundle(url: URL(fileURLWithPath: home)),
           original.config.id == config.id, Self.fileID(of: original.url) == homeID {
            copied = true
            config.id = UUID().uuidString
            config.macAddress = nil   // a fresh one is generated and saved on next start
            // Resuming would bring back the original's running system, address and all.
            try? FileManager.default.removeItem(at: stateURL)
            try? FileManager.default.removeItem(at: file("state.json"))
            SnapshotStore(machine: url).forgetMemory()
            // Ready-made Linux: a new instance ID makes cloud-init treat the copy as a
            // new machine on its next boot: fresh SSH host keys, and its own hostname.
            if exists("seed.iso") {
                do {
                    try CloudInit.renewSeed(file("seed.iso"), instanceID: config.id,
                                            hostname: CloudInit.hostname(for: displayName))
                } catch { Log.info("\(displayName): couldn't renew cloud-init seed: \(error)") }
            }
            Log.info("\(displayName): copy of \(home), given a new identity")
        }
        if copied || config.home != here || config.homeFileID != fid {
            config.home = here
            config.homeFileID = fid
            try? save()
        }
        return copied
    }

    // MARK: - Single-instance lock
    //
    // Each running machine is owned by one Terrarium process. The owner holds an
    // flock on `.lock` and writes its pid to `.pid`, so a second double-click
    // can find and activate the process that is already running it.

    func acquireLock() -> Bool {
        let fd = open(file(".lock").path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return false }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return false }
        lockFD = fd
        try? "\(getpid())".write(to: file(".pid"), atomically: true, encoding: .utf8)
        return true
    }

    func releaseLock() {
        guard lockFD >= 0 else { return }
        try? FileManager.default.removeItem(at: file(".pid"))
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }

    /// The pid of another Terrarium process currently running this machine, if any.
    func runningOwnerPID() -> pid_t? {
        if lockFD >= 0 { return getpid() }
        let fd = open(file(".lock").path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return nil
        }
        guard let s = try? String(contentsOf: file(".pid"), encoding: .utf8),
              let pid = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)),
              kill(pid, 0) == 0 else { return nil }
        return pid
    }
}
