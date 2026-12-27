import AppKit

/// Machine ▸ Open in Terminal: a Mac terminal window logged in to a ready-made
/// Linux machine over SSH, with the keys cloud-init put there.
enum TerminalLogin {
    /// The private keys whose public halves new machines get (see CloudInit.hostSSHKeys).
    static func keyFiles(in ssh: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")) -> [String] {
        let files = Set((try? FileManager.default.contentsOfDirectory(atPath: ssh.path)) ?? [])
        // The usual id_… keys first: ssh stops to ask for the passphrase of each
        // locked key it comes to, even if a later one would open the door.
        return files.filter { $0.hasSuffix(".pub") && files.contains(String($0.dropLast(4))) }
            .sorted { ($0.hasPrefix("id_") ? 0 : 1, $0) < ($1.hasPrefix("id_") ? 0 : 1, $1) }
            .map { ssh.appendingPathComponent(String($0.dropLast(4))).path }
    }

    /// Host keys are remembered by machine, not address: addresses get reused, and
    /// ssh would take the next machine for an impostor. Kept out of ~/.ssh.
    static var knownHosts: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Terrarium/known_hosts")
    }

    /// What to pass to ssh.
    static func arguments(user: String, ip: String, machineID: String, keys: [String], knownHosts: String) -> [String] {
        var args = ["-o", "HostKeyAlias=terrarium-\(machineID)", "-o", "UserKnownHostsFile=\"\(knownHosts)\"",
                    "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=10"]
        for key in keys { args += ["-i", key] }
        return args + ["-l", user, ip]
    }

    static func script(user: String, ip: String, machineID: String, keys: [String], knownHosts: String) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let args = arguments(user: user, ip: ip, machineID: machineID, keys: keys, knownHosts: knownHosts)
        return """
        #!/bin/sh
        rm -f "$0"
        clear
        exec /usr/bin/ssh \(args.map(q).joined(separator: " "))

        """
    }

    /// Opens the user's terminal app: whichever opens .command files.
    static func open(_ machine: MachineBundle, ip: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: knownHosts.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dir = fm.temporaryDirectory.appendingPathComponent("terrarium-terminal/\(machine.config.id)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(machine.displayName).command")   // the window's title
        let user = CloudInit.user(inSeed: machine.file("seed.iso")) ?? CloudInit.defaultUser()
        try script(user: user, ip: ip, machineID: machine.config.id, keys: keyFiles(), knownHosts: knownHosts.path)
            .write(to: file, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        if !NSWorkspace.shared.open(file) { throw VMError("No app opens Terminal scripts (.command files).") }
    }
}
