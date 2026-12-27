import Foundation

/// The sizes offered for a machine: round numbers, never more than this Mac has.
enum SizeChoices {
    static let hostCPUs = ProcessInfo.processInfo.activeProcessorCount
    /// Leaves 2 GB for macOS itself.
    static let hostMemoryGiB = max(2, Int(ProcessInfo.processInfo.physicalMemory >> 30) - 2)

    /// The size of the drive holding `url`. Not its free space: a machine's disk
    /// takes up room only as it fills.
    static func driveGiB(at url: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int {
        let total = (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity
        return total.map { $0 >> 30 } ?? 1024
    }

    /// `current` is always offered, even if odd or from a bigger Mac.
    static func cpus(current: Int, host: Int = hostCPUs) -> [Int] {
        merge(Array(1...4) + Array(stride(from: 6, through: 64, by: 2)) + [host], upTo: host, current)
    }

    static func memoryGiB(current: Int, host: Int = hostMemoryGiB) -> [Int] {
        merge([1, 2, 4, 6, 8, 12, 16, 20, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512], upTo: host, current)
    }

    /// For a slider: steps of 4 GB up to 128, then twice the step each time the size doubles.
    static func diskGiB(current: Int, from minimum: Int = 8, drive: Int) -> [Int] {
        var sizes = Array(stride(from: 8, through: 128, by: 4)), step = 8
        while let last = sizes.last, last < drive {
            sizes += (1...16).map { last + $0 * step }
            step *= 2
        }
        return merge([minimum] + sizes.filter { $0 >= minimum }, upTo: drive, current)
    }

    static func label(_ gib: Int) -> String {
        gib >= 1024 && gib % 1024 == 0 ? "\(gib / 1024) TB" : "\(gib) GB"
    }

    private static func merge(_ sizes: [Int], upTo limit: Int, _ current: Int) -> [Int] {
        Set(sizes.filter { $0 <= limit } + [current]).sorted()
    }
}
