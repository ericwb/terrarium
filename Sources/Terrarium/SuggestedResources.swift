import Foundation

/// The CPUs, memory and disk a new machine starts out with.
struct SuggestedResources: Equatable {
    var cpus: Int
    var memoryGiB: Int
    var diskGiB: Int

    /// What each kind of machine runs well with.
    static func ideal(kind: MachineKind, image: CloudImage?, desktop: Desktop?) -> SuggestedResources {
        switch kind {
        case .macOS: return .init(cpus: 4, memoryGiB: 8, diskGiB: 80)
        case .container: return .init(cpus: 4, memoryGiB: 4, diskGiB: 64)   // containers have no disk of their own
        case .linux:
            // Without 3D acceleration the CPUs draw the desktop.
            if desktop != nil { return .init(cpus: 6, memoryGiB: 8, diskGiB: 64) }
            if image?.role == .githubRunner { return .init(cpus: 4, memoryGiB: 8, diskGiB: 64) }
            if image?.family == .alpine { return .init(cpus: 2, memoryGiB: 1, diskGiB: 16) }
            // A disc may well install a desktop; a ready-made shell needs less room.
            return .init(cpus: 4, memoryGiB: 4, diskGiB: image == nil ? 64 : 32)
        }
    }

    /// Scaled down to leave the Mac at least half its cores and memory.
    func fitting(cores: Int = SizeChoices.hostCPUs,
                 memoryGiB total: Int = Int(ProcessInfo.processInfo.physicalMemory >> 30),
                 driveGiB: Int = SizeChoices.driveGiB()) -> SuggestedResources {
        func largest(_ sizes: [Int], _ limit: Int) -> Int { sizes.last { $0 <= limit } ?? sizes[0] }
        return .init(cpus: largest(SizeChoices.cpus(current: 1, host: cores), min(cpus, cores / 2)),
                     memoryGiB: largest(SizeChoices.memoryGiB(current: 1, host: total), min(memoryGiB, total / 2)),
                     diskGiB: largest(SizeChoices.diskGiB(current: 8, drive: driveGiB), diskGiB))
    }
}
