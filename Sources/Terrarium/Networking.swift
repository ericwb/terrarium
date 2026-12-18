import Foundation
import Security
import Virtualization

/// How a VM's network card is connected, stored in config.json as `network`:
/// "nat" (default), "none", or "bridged:<interface id>" (e.g. "bridged:en0").
enum NetworkMode: Hashable {
    case shared          // NAT through the Mac: guest gets 192.168.64.x, reachable from the Mac
    case disconnected    // the card is present but unplugged
    case bridged(String) // the guest joins the Mac's LAN as its own device

    init(_ raw: String?) {
        switch raw {
        case "none": self = .disconnected
        case let s? where s.hasPrefix("bridged:"): self = .bridged(String(s.dropFirst(8)))
        default: self = .shared
        }
    }

    var raw: String {
        switch self {
        case .shared: return "nat"
        case .disconnected: return "none"
        case .bridged(let id): return "bridged:\(id)"
        }
    }

    var label: String {
        switch self {
        case .shared: return "Shared with Mac (NAT)"
        case .disconnected: return "Disconnected"
        case .bridged(let id):
            let name = VZBridgedNetworkInterface.networkInterfaces.first { $0.identifier == id }?.localizedDisplayName
            return "Bridged: \(name ?? id) (\(id))"
        }
    }

    /// The attachment for this mode; nil unplugs the card.
    func attachment() -> VZNetworkDeviceAttachment? {
        switch self {
        case .shared: return VZNATNetworkDeviceAttachment()
        case .disconnected: return nil
        case .bridged(let id):
            guard Networking.canBridge,
                  let iface = VZBridgedNetworkInterface.networkInterfaces.first(where: { $0.identifier == id })
            else { return VZNATNetworkDeviceAttachment() }   // fall back rather than fail to boot
            return VZBridgedNetworkDeviceAttachment(interface: iface)
        }
    }
}

enum Networking {
    /// Bridging needs Apple's restricted `com.apple.vm.networking` entitlement.
    static let canBridge: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let v = SecTaskCopyValueForEntitlement(task, "com.apple.vm.networking" as CFString, nil)
        return (v as? Bool) == true
    }()

    static var choices: [NetworkMode] {
        [.shared] + VZBridgedNetworkInterface.networkInterfaces.map { .bridged($0.identifier) } + [.disconnected]
    }

    /// A NAT guest's address, from macOS's DHCP server leases.
    static func ipAddress(forMAC mac: String?) -> String? { lease(forMAC: mac)?.ip }

    /// The newest lease for `mac`: its address and expiry (renewed each time the
    /// guest asks, so a newer expiry means the guest is up and on the network).
    static func lease(forMAC mac: String?) -> (ip: String, expiry: UInt64)? {
        guard let mac, let text = try? String(contentsOfFile: "/var/db/dhcpd_leases", encoding: .utf8) else { return nil }
        return lease(forMAC: mac, inLeases: text)
    }

    /// The newest lease for `mac` in the text of a dhcpd_leases file.
    static func ipAddress(forMAC mac: String, inLeases text: String) -> String? {
        lease(forMAC: mac, inLeases: text)?.ip
    }

    static func lease(forMAC mac: String, inLeases text: String) -> (ip: String, expiry: UInt64)? {
        let want = normalize(mac)
        // Entries look like: { ip_address=192.168.64.5  hw_address=1,2:4f:...  lease=0x6b22... }.
        // A guest can hold several (firmware, initramfs, system): take the newest lease.
        var best: (ip: String, lease: UInt64)?
        var ip: String?, matches = false, lease: UInt64 = 0
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l == "{" { ip = nil; matches = false; lease = 0 }
            if l.hasPrefix("ip_address=") { ip = String(l.dropFirst(11)) }
            if l.hasPrefix("lease=0x") { lease = UInt64(l.dropFirst(8), radix: 16) ?? 0 }
            if l.hasPrefix("hw_address="), let comma = l.firstIndex(of: ",") {
                let value = normalize(String(l[l.index(after: comma)...]))
                // "1,<mac>" for most clients; "ff,<IAID><DUID>" for DUID clients such
                // as Alpine's dhcpcd, whose DUID-LL/LLT ends with the MAC address.
                matches = value == want || (l.hasPrefix("hw_address=ff,") && value.hasSuffix(":" + want))
            }
            if l == "}", matches, let ip, lease >= (best?.lease ?? 0) { best = (ip, lease) }
        }
        return best.map { ($0.ip, $0.lease) }
    }

    /// "02:0f:..." and "2:f:..." are the same address; the lease file drops leading zeros.
    private static func normalize(_ mac: String) -> String {
        mac.lowercased().split(separator: ":").map { String(Int($0, radix: 16) ?? 0, radix: 16) }.joined(separator: ":")
    }
}
