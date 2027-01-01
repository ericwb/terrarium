import Foundation

/// A point a machine can go back to: its disk, settings and, where the Mac can
/// save it, memory. Kept in the machine's own package:
///
///     snapshots/<id>/   snapshot.json, config.json, disk.img, efi.vars or aux.img,
///                       and with memory: state.vzsave, state.json
///
/// On APFS the copies are clones, which share their data with the original until
/// one of them changes.
struct Snapshot: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var date = Date()
}

/// The files behind snapshots. Only call while the machine is paused or stopped.
struct SnapshotStore {
    let machine: URL

    /// What a snapshot keeps besides settings. Firmware settings differ by guest: Linux
    /// has efi.vars, macOS aux.img.
    private static let kept = ["disk.img", "efi.vars", "aux.img"]
    /// Saved memory, and how the machine was set up when it was saved.
    static let memory = ["state.vzsave", "state.json"]

    private var folder: URL { machine.appendingPathComponent("snapshots") }
    private var staging: URL { machine.appendingPathComponent("restoring") }
    private var fm: FileManager { .default }
    func folder(of id: String) -> URL { folder.appendingPathComponent(id) }

    /// Oldest first. A folder without snapshot.json was never finished.
    func all() -> [Snapshot] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { id in
            (try? Data(contentsOf: folder(of: id).appendingPathComponent("snapshot.json")))
                .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        }.sorted { $0.date < $1.date }
    }

    func hasMemory(_ s: Snapshot) -> Bool {
        fm.fileExists(atPath: folder(of: s.id).appendingPathComponent("state.vzsave").path)
    }

    /// Check the actual copy before publishing a snapshot or changing the live VM.
    /// Optional firmware and memory may be absent, but the disk must always be there.
    private func requireDisk(in directory: URL) throws {
        let disk = directory.appendingPathComponent("disk.img")
        let attributes = try fm.attributesOfItem(atPath: disk.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.uint64Value ?? 0 > 0 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: disk.path])
        }
    }

    // MARK: Taking

    /// Makes the snapshot's folder, for the machine's memory to be saved in.
    func begin(_ s: Snapshot) throws { try fm.createDirectory(at: folder(of: s.id), withIntermediateDirectories: true) }

    /// Copies the disk and settings, then marks the snapshot complete. `withSavedMemory`:
    /// also what a suspended machine will resume from.
    func finish(_ s: Snapshot, config: MachineConfig, withSavedMemory: Bool = false) throws {
        let dir = folder(of: s.id)
        for name in Self.kept + (withSavedMemory ? Self.memory : []) {
            let source = machine.appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path) else { continue }
            let h = try FileHandle(forUpdating: source)
            try h.synchronize()
            try h.close()
            try fm.copyItem(at: source, to: dir.appendingPathComponent(name))
        }
        try requireDisk(in: dir)
        try JSONEncoder().encode(config).write(to: dir.appendingPathComponent("config.json"))
        try JSONEncoder().encode(s).write(to: dir.appendingPathComponent("snapshot.json"), options: .atomic)
    }

    func delete(_ id: String) throws { try fm.removeItem(at: folder(of: id)) }

    // MARK: Going back

    /// Puts a snapshot's files in place of the machine's and returns the settings to
    /// use. The snapshot stays. Everything is copied before anything is replaced, and
    /// an interrupted replacement is completed by `finishRestoring`.
    func restore(_ s: Snapshot, current: MachineConfig) throws -> MachineConfig {
        let dir = folder(of: s.id)
        var config = try JSONDecoder().decode(MachineConfig.self, from: Data(contentsOf: dir.appendingPathComponent("config.json")))
        // The machine stays the one it is now, even if it's a copy made since.
        config.id = current.id
        config.macAddress = current.macAddress ?? config.macAddress
        config.home = current.home
        config.homeFileID = current.homeFileID

        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for name in Self.kept + Self.memory where fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
                try fm.copyItem(at: dir.appendingPathComponent(name), to: staging.appendingPathComponent(name))
            }
            try requireDisk(in: staging)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: staging.appendingPathComponent("config.json"))
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        // Memory saved with today's disk must never meet the snapshot's.
        for name in Self.memory { try? fm.removeItem(at: machine.appendingPathComponent(name)) }
        try Data().write(to: staging.appendingPathComponent("ready"))
        try finishRestoring()
        return config
    }

    /// Completes a restore that was cut short, or drops one that hadn't started
    /// replacing files, along with unfinished snapshots. Returns true if files changed.
    @discardableResult
    func finishRestoring() throws -> Bool {
        for id in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where !fm.fileExists(atPath: folder(of: id).appendingPathComponent("snapshot.json").path) {
            try? fm.removeItem(at: folder(of: id))
        }
        guard fm.fileExists(atPath: staging.path) else { return false }
        let ready = fm.fileExists(atPath: staging.appendingPathComponent("ready").path)
        if ready {
            for name in Self.kept + Self.memory + ["config.json"] {
                let new = staging.appendingPathComponent(name)
                guard fm.fileExists(atPath: new.path) else { continue }   // already moved
                guard rename(new.path, machine.appendingPathComponent(name).path) == 0 else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.init(rawValue: errno) ?? .EIO)])
                }
            }
        }
        try fm.removeItem(at: staging)
        return ready
    }

    /// For a Finder copy: resuming would bring back the original's running system,
    /// address and all. The disks stay.
    func forgetMemory() {
        for s in all() { for name in Self.memory { try? fm.removeItem(at: folder(of: s.id).appendingPathComponent(name)) } }
    }
}
