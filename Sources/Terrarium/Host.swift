/// What this Mac can do. Intel Macs run x86_64 Linux VMs only: macOS guests,
/// suspend/resume, Rosetta and Apple's container runtime need Apple silicon.
enum Host {
    #if arch(arm64)
    static let isAppleSilicon = true
    static let guestArchitecture = "ARM64"
    #else
    static let isAppleSilicon = false
    static let guestArchitecture = "x86_64"
    #endif
}
