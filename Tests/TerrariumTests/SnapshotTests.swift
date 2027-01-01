import Foundation
import Testing
@testable import Terrarium

@Suite struct SnapshotTests {
    private let fm = FileManager.default

    private func machine() throws -> (URL, SnapshotStore, MachineConfig) {
        let url = fm.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString).terra")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        var c = MachineConfig(kind: .linux, cpus: 2, memoryMiB: 1024)
        c.macAddress = "aa:bb"
        try put("old disk", url, "disk.img"); try put("old vars", url, "efi.vars")
        try JSONEncoder().encode(c).write(to: url.appendingPathComponent("config.json"))
        return (url, SnapshotStore(machine: url), c)
    }
    private func put(_ s: String, _ url: URL, _ name: String) throws { try Data(s.utf8).write(to: url.appendingPathComponent(name)) }
    private func text(_ url: URL, _ name: String) -> String? { try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8) }

    private func take(_ store: SnapshotStore, _ name: String, _ c: MachineConfig, memory: String? = nil) throws -> Snapshot {
        let s = Snapshot(name: name)
        try store.begin(s)
        if let memory { try put(memory, store.folder(of: s.id), "state.vzsave") }
        try store.finish(s, config: c)
        return s
    }

    @Test func goesBackAndKeepsTheSnapshot() throws {
        var (url, store, c) = try machine(); defer { try? fm.removeItem(at: url) }
        let s = try take(store, "Before", c, memory: "old memory")
        #expect(store.hasMemory(s))
        c.cpus = 8; c.home = "/new/place"
        for _ in 1...2 {   // twice: going back mustn't use the snapshot up
            try put("new disk", url, "disk.img"); try put("new memory", url, "state.vzsave")
            let back = try store.restore(s, current: c)
            #expect(text(url, "disk.img") == "old disk")
            #expect(text(url, "state.vzsave") == "old memory")
            #expect(back.cpus == 2)
            #expect(back.id == c.id && back.home == "/new/place")
            #expect(try MachineBundle(url: url).config.cpus == 2)
        }
        #expect(store.all() == [s])
        #expect(!fm.fileExists(atPath: url.appendingPathComponent("restoring").path))
    }

    /// Resuming today's memory on the snapshot's disk would wreck its file system.
    @Test func memoryNeverMeetsAnotherDisk() throws {
        let (url, store, c) = try machine(); defer { try? fm.removeItem(at: url) }
        let s = try take(store, "Disk only", c)
        try put("today", url, "state.vzsave"); try put("{}", url, "state.json")
        _ = try store.restore(s, current: c)
        #expect(text(url, "state.vzsave") == nil && text(url, "state.json") == nil)
    }

    @Test func incompleteSnapshotLeavesTheLiveMachineUntouched() throws {
        let (url, store, c) = try machine(); defer { try? fm.removeItem(at: url) }
        let s = try take(store, "Before", c, memory: "old memory")
        let disk = store.folder(of: s.id).appendingPathComponent("disk.img")
        try fm.removeItem(at: disk)
        try put("new disk", url, "disk.img"); try put("new vars", url, "efi.vars")
        try put("new memory", url, "state.vzsave"); try put("new state", url, "state.json")
        var current = c
        current.cpus = 8
        try JSONEncoder().encode(current).write(to: url.appendingPathComponent("config.json"))

        #expect(throws: (any Error).self) { try store.restore(s, current: current) }
        #expect(text(url, "disk.img") == "new disk")
        #expect(text(url, "efi.vars") == "new vars")
        #expect(text(url, "state.vzsave") == "new memory")
        #expect(text(url, "state.json") == "new state")
        #expect(try MachineBundle(url: url).config.cpus == 8)
        #expect(!fm.fileExists(atPath: url.appendingPathComponent("restoring").path))
    }

    @Test func cannotPublishASnapshotWithoutAUsableDisk() throws {
        let (url, store, c) = try machine(); defer { try? fm.removeItem(at: url) }
        try fm.removeItem(at: url.appendingPathComponent("disk.img"))
        #expect(throws: (any Error).self) { try take(store, "Missing", c) }
        try put("", url, "disk.img")
        #expect(throws: (any Error).self) { try take(store, "Empty", c) }
        #expect(store.all().isEmpty)
    }

    @Test func finishesAnInterruptedRestore() throws {
        let (url, store, _) = try machine(); defer { try? fm.removeItem(at: url) }
        let staging = url.appendingPathComponent("restoring")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try put("half copied", staging, "disk.img")
        #expect(try !store.finishRestoring())               // not ready: nothing replaced
        #expect(text(url, "disk.img") == "old disk")

        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try put("restored vars", staging, "efi.vars"); try put("restored memory", url, "state.vzsave")   // disk and memory already moved
        try put("", staging, "ready")
        #expect(try store.finishRestoring())
        #expect(text(url, "efi.vars") == "restored vars" && text(url, "state.vzsave") == "restored memory")
    }

    @Test func unfinishedSnapshotsAreNotOffered() throws {
        let (url, store, c) = try machine(); defer { try? fm.removeItem(at: url) }
        let broken = Snapshot(name: "Cut short")
        try store.begin(broken)
        #expect(store.all().isEmpty)
        try store.finishRestoring()
        #expect(!fm.fileExists(atPath: store.folder(of: broken.id).path))
        let a = try take(store, "A", c), b = try take(store, "B", c)
        #expect(store.all() == [a, b])
        try store.delete(a.id)
        #expect(store.all() == [b])
    }

    @Test func aCopyForgetsMemoryButKeepsDisks() throws {
        let (url, store, c) = try machine(); defer { try? fm.removeItem(at: url) }
        let s = try take(store, "Before", c, memory: "running")
        store.forgetMemory()
        #expect(!store.hasMemory(s))
        #expect(text(store.folder(of: s.id), "disk.img") == "old disk")
    }
}
