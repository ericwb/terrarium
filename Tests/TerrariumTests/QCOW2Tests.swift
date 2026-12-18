import Compression
import Foundation
import Testing
@testable import Terrarium

/// Builds small qcow2 v3 images by hand and checks the converter's raw output.
@Suite struct QCOW2Tests {
    let clusterBits = 16
    var cluster: Int { 1 << clusterBits }
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("terrarium-qcow2-\(UUID())")

    init() throws { try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true) }

    func put<T: FixedWidthInteger>(_ v: T, _ d: inout Data, at: Int) {
        withUnsafeBytes(of: v.bigEndian) { d.replaceSubrange(at..<at + MemoryLayout<T>.size, with: $0) }
    }

    func deflate(_ input: Data) -> Data {
        var out = Data(count: input.count + 1024)
        let n = out.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return out.prefix(n)
    }

    func pattern(_ seed: UInt8) -> Data { Data((0..<cluster).map { UInt8(truncatingIfNeeded: $0 * 7) &+ seed }) }

    /// Guest clusters: 0 = plain data, 1 = unallocated, 2 = compressed, 3 = zero flag, 4 = plain zeros.
    /// Host layout: header | L1 | L2 | data 0 | data 4 | compressed 2.
    func makeImage(version: UInt32 = 3, incompatible: UInt64 = 0, clusters: Int = 5) throws -> URL {
        let size = UInt64(clusters * cluster)
        var file = Data(count: 5 * cluster)
        put(UInt32(0x514649FB), &file, at: 0)
        put(version, &file, at: 4)
        put(UInt32(clusterBits), &file, at: 20)
        put(size, &file, at: 24)
        put(UInt32(1), &file, at: 36)                     // L1 entries
        put(UInt64(cluster), &file, at: 40)               // L1 offset
        put(incompatible, &file, at: 72)
        put(UInt32(4), &file, at: 96)                     // refcount order
        put(UInt32(104), &file, at: 100)                  // header length
        let l2 = 2 * cluster
        put(UInt64(l2) | (1 << 63), &file, at: cluster)  // L1[0] → L2
        let copied: UInt64 = 1 << 63
        file.replaceSubrange(3 * cluster..<4 * cluster, with: pattern(1))
        put(UInt64(3 * cluster) | copied, &file, at: l2 + 0 * 8)
        let compressed = deflate(pattern(2))
        let cOffset = UInt64(5 * cluster)
        file.append(compressed)
        let x = UInt64(62 - (clusterBits - 8))
        let sectors = UInt64((compressed.count + 511) / 512)
        put((1 << 62) | ((sectors - 1) << x) | cOffset, &file, at: l2 + 2 * 8)
        put(UInt64(1), &file, at: l2 + 3 * 8)             // reads as zeros
        put(UInt64(4 * cluster) | copied, &file, at: l2 + 4 * 8)   // allocated, all zeros
        let url = tmp.appendingPathComponent("test-\(UUID()).qcow2")
        try file.write(to: url)
        return url
    }

    @Test func convertsEveryKindOfCluster() throws {
        let src = try makeImage(), dst = tmp.appendingPathComponent("out.raw")
        try QCOW2.convert(src, toRaw: dst)
        let raw = try Data(contentsOf: dst)
        #expect(raw.count == 5 * cluster)
        #expect(raw.subdata(in: 0..<cluster) == pattern(1))
        #expect(raw.subdata(in: cluster..<2 * cluster).allSatisfy { $0 == 0 })
        #expect(raw.subdata(in: 2 * cluster..<3 * cluster) == pattern(2))
        #expect(raw.subdata(in: 3 * cluster..<5 * cluster).allSatisfy { $0 == 0 })
    }

    @Test func outputIsSparse() throws {
        // 64 MB virtual disk (APFS keeps very small files fully allocated).
        let src = try makeImage(clusters: 1024), dst = tmp.appendingPathComponent("sparse.raw")
        try QCOW2.convert(src, toRaw: dst)
        let values = try dst.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        #expect(values.fileSize == 1024 * cluster)
        let allocated = values.totalFileAllocatedSize ?? .max
        #expect(allocated <= 4 * cluster, "only the data clusters should take space, got \(allocated)")
    }

    @Test func version2() throws {
        let dst = tmp.appendingPathComponent("v2.raw")
        try QCOW2.convert(try makeImage(version: 2), toRaw: dst)
        #expect(try Data(contentsOf: dst).prefix(cluster) == pattern(1))
    }

    @Test func rejectsNonQCOW2() throws {
        let f = tmp.appendingPathComponent("junk.img")
        try Data(count: 4096).write(to: f)
        #expect(throws: QCOW2.Error.self) { try QCOW2.convert(f, toRaw: tmp.appendingPathComponent("x.raw")) }
    }

    @Test func rejectsUnsupportedFeatures() throws {
        let f = try makeImage(incompatible: 1 << 4)
        #expect(throws: QCOW2.Error.self) { try QCOW2.convert(f, toRaw: tmp.appendingPathComponent("y.raw")) }
    }
}
