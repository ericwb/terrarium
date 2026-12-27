import AppKit

/// What a running machine can be asked to do from outside (the `terrarium`
/// command). Sent as a distributed notification to the Terrarium process that
/// runs the machine; each one does what the Machine menu item of that name does.
enum RemoteAction: String {
    case shutDown = "shut-down"   // ask the guest to shut down (power button)
    case forceStop = "force-stop" // pull the plug
    case suspend                  // save memory and quit (VMs on Apple silicon; others stop)

    static let notification = Notification.Name("local.terrarium.control")

    /// Notification object: "<action> <machine id>".
    /// Quits from the run loop, as a menu click does. Called straight from the
    /// notification's main-queue block, terminate's wait for the machine to
    /// suspend would block the very queue that work runs on.
    @MainActor static func quitApp() {
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    static func parse(_ object: String?) -> (RemoteAction, String)? {
        guard let parts = object?.split(separator: " ", maxSplits: 1), parts.count == 2,
              let action = RemoteAction(rawValue: String(parts[0])) else { return nil }
        return (action, String(parts[1]))
    }
}

/// `terrarium list | new | start | stop | suspend | ip | ssh | snapshot | help`: the app's executable
/// doubles as a command-line tool (Terrarium ▸ Install Command Line Tool… links
/// it into /usr/local/bin). Machines are found in ~/Machines and by Spotlight.
@MainActor
enum TerrariumCLI {
    static let commands: Set<String> = ["list", "ls", "start", "stop", "suspend", "ip", "ssh", "new", "snapshot", "help", "--help", "-h"]

    /// Runs a command and returns its exit code, or nil to start the app normally.
    static func run(_ args: [String]) -> Int32? {
        // Through the `terrarium` link everything is a command; the app's own
        // executable only treats known commands as such (it also gets --open, -NS… flags).
        let invokedAsTool = (args.first as NSString?)?.lastPathComponent == "terrarium"
        guard invokedAsTool || (args.count > 1 && commands.contains(args[1])) else { return nil }
        let command = args.count > 1 ? args[1] : "help"
        let rest = Array(args.dropFirst(2))
        do {
            switch command {
            case "list", "ls": return try list(rest)
            case "start": return try start(rest)
            case "stop": return try stop(rest)
            case "suspend": return try control(.suspend, rest, timeout: 120)
            case "ip": return try ip(rest)
            case "ssh": return try ssh(rest)
            case "new": return try new(rest)
            case "snapshot": return try snapshot(rest)
            case "help", "--help", "-h": print(usage); return 0
            default:
                err("terrarium: unknown command “\(command)”.\n\n\(usage)")
                return 64
            }
        } catch let e as CLIError {
            err("terrarium: \(e.message)")
            return e.code
        } catch {
            err("terrarium: \(error.localizedDescription)")
            return 1
        }
    }

    static let usage = """
    Usage: terrarium <command> [options]

      list [--json]               Machines in ~/Machines and elsewhere (Spotlight),
                                  with their state and IP address
      start <machine> [--wait]    Start a machine in its own Terrarium window.
                                  --wait: until it's running and, for VMs on the
                                  shared network, until it has an IP address
      stop <machine> [--force]    Shut down: the guest gets the power button.
                                  --force: stop it at once, like pulling the plug
      suspend <machine>           Save its memory and quit (Apple silicon VMs;
                                  others shut down), like quitting Terrarium
      ip <machine>                Its IP address on the shared network
      ssh [--user <name>] <machine> [command…]
                                  Log in with your SSH key, or run a command.
                                  --user: for machines you installed yourself

      new <system> [options]      Create a ready-made Linux machine in ~/Machines.
                                  Asks for a password. `new --list`: the systems
        --name <name>             --user <name>
        --desktop kde|gnome       --cpus <n>  --memory <GB>  --disk <GB>
        --share-home              --password-stdin
        --start, --wait           Start it too, as `start` does
      new --container <image> [--ports 8080:80] [--command "…"]
                                  Create a container; also takes --name, --cpus,
                                  --memory, --share-home, --start

      snapshot take <machine> [name]
      snapshot list <machine>
      snapshot restore <machine> <snapshot> [--discard-current]
                                  Go back. Saves the present as a snapshot first,
                                  unless --discard-current
      snapshot delete <machine> <snapshot>

    <machine> is a name from `terrarium list` (any case) or a path to a .terra file.
    Example: terrarium ssh "Debian 13" uname -a
    """

    struct CLIError: Error {
        let message: String
        var code: Int32 = 1
    }

    // MARK: Commands

    private static func list(_ args: [String]) throws -> Int32 {
        let machines = findMachines()
        let rows = machines.map { m -> [String: String] in
            ["name": m.displayName, "kind": kindName(m.config), "state": state(of: m),
             "ip": address(of: m) ?? "", "path": m.url.path]
        }
        if args.contains("--json") {
            let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            return 0
        }
        if rows.isEmpty { print("No machines found in ~/Machines (or by Spotlight)."); return 0 }
        let cols = ["NAME", "KIND", "STATE", "IP", "PATH"], keys = ["name", "kind", "state", "ip", "path"]
        var widths = cols.map(\.count)
        for r in rows { for (i, k) in keys.enumerated() { widths[i] = max(widths[i], (r[k] ?? "").count) } }
        func line(_ values: [String]) -> String {
            values.enumerated().map { i, v in i == values.count - 1 ? v : v.padding(toLength: widths[i] + 2, withPad: " ", startingAt: 0) }.joined()
        }
        print(line(cols))
        for r in rows { print(line(keys.map { (r[$0] ?? "").isEmpty ? "-" : r[$0]! })) }
        return 0
    }

    static func start(_ args: [String]) throws -> Int32 {
        let m = try machine(named: args)
        // --wait wants the guest's own DHCP request, not a lease left from last time.
        // A resumed machine doesn't ask again: its network is already up.
        let staleLease = Networking.lease(forMAC: m.config.macAddress)?.expiry
        var resuming = false
        if let pid = m.runningOwnerPID() {
            err("\(m.displayName) is already running (pid \(pid)).")   // stdout is just the IP
            resuming = true   // up already: any lease will do
        } else {
            resuming = FileManager.default.fileExists(atPath: m.stateURL.path)
            try launch(m)
            err("Starting \(m.displayName)…")
        }
        guard args.contains("--wait") else { return 0 }
        guard waitUntil(timeout: 60, { m.runningOwnerPID() != nil }) else {
            throw CLIError(message: "\(m.displayName) didn't start. See ~/Library/Logs/Terrarium.log.")
        }
        guard m.config.kind != .container, NetworkMode(m.config.network) == .shared else { return 0 }
        // A first start may download and prepare an image: allow a while.
        var ip: String?
        let ok = waitUntil(timeout: 900) {
            guard m.runningOwnerPID() != nil else { return true }   // it stopped: give up
            let current = reloaded(m)
            guard let lease = Networking.lease(forMAC: current.config.macAddress) else { return false }
            if resuming || staleLease == nil || lease.expiry != staleLease { ip = lease.ip }
            return ip != nil
        }
        guard ok, let ip else { throw CLIError(message: "\(m.displayName) has no IP address yet.") }
        print(ip)
        return 0
    }

    private static func stop(_ args: [String]) throws -> Int32 {
        args.contains("--force") ? try control(.forceStop, args, timeout: 30) : try control(.shutDown, args, timeout: 90)
    }

    private static func control(_ action: RemoteAction, _ args: [String], timeout: TimeInterval) throws -> Int32 {
        let m = try machine(named: args)
        guard let pid = m.runningOwnerPID() else {
            print("\(m.displayName) isn’t running\(state(of: m) == "suspended" ? " (it’s suspended)" : "").")
            return 0
        }
        DistributedNotificationCenter.default().postNotificationName(
            RemoteAction.notification, object: "\(action.rawValue) \(m.config.id)", userInfo: nil, deliverImmediately: true)
        let verb = [RemoteAction.shutDown: "Shutting down", .forceStop: "Stopping", .suspend: "Suspending"][action]!
        print("\(verb) \(m.displayName)…")
        if waitUntil(timeout: timeout, { kill(pid, 0) != 0 }) {
            print("\(m.displayName) \(action == .suspend && state(of: m) == "suspended" ? "is suspended" : "stopped").")
            return 0
        }
        let hint = action == .shutDown ? " The guest may be ignoring the power button: try `terrarium stop --force`." : ""
        throw CLIError(message: "\(m.displayName) is still running after \(Int(timeout)) seconds.\(hint)", code: 2)
    }

    private static func ip(_ args: [String]) throws -> Int32 {
        let m = try machine(named: args)
        if m.config.kind == .container {
            throw CLIError(message: "\(m.displayName) is a container: reach it through its published ports on localhost.")
        }
        guard NetworkMode(m.config.network) == .shared else {
            throw CLIError(message: "\(m.displayName) isn’t on the shared network, so Terrarium doesn’t know its address.")
        }
        guard let ip = address(of: m) else {
            throw CLIError(message: "\(m.displayName) has no IP address yet\(m.runningOwnerPID() == nil ? " (it isn’t running)" : "").")
        }
        print(ip)
        return 0
    }

    // MARK: Machines

    /// ~/Machines, then anything else Spotlight knows of (not in the Trash).
    static func findMachines() -> [MachineBundle] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let dir = home.appendingPathComponent("Machines")
        var paths = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".terra") }.map { dir.appendingPathComponent($0).path }
        paths += spotlight().filter { !$0.contains("/.Trash/") }
        var seen = Set<String>(), out: [MachineBundle] = []
        for p in paths {
            let std = URL(fileURLWithPath: p).standardizedFileURL.path
            guard seen.insert(std).inserted, let m = try? MachineBundle(url: URL(fileURLWithPath: std)) else { continue }
            out.append(m)
        }
        return out.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private static func spotlight() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["kMDItemContentType == 'local.terrarium.machine'"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// A machine by path, or by name (case-insensitive) among `findMachines()`.
    static func machine(named args: [String]) throws -> MachineBundle {
        guard let name = args.first(where: { !$0.hasPrefix("--") }) else {
            throw CLIError(message: "which machine? See `terrarium list`.", code: 64)
        }
        let path = (name as NSString).expandingTildeInPath
        if name.contains("/") || name.hasSuffix(".terra") {
            guard let m = try? MachineBundle(url: URL(fileURLWithPath: path)) else {
                throw CLIError(message: "\(name) isn’t a Terrarium machine.")
            }
            return m
        }
        let all = findMachines()
        let matches = all.filter { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
        if matches.count == 1 { return matches[0] }
        if matches.count > 1 {
            throw CLIError(message: "several machines are called “\(name)”; give a path:\n"
                           + matches.map { "  \($0.url.path)" }.joined(separator: "\n"))
        }
        let close = all.filter { $0.displayName.localizedCaseInsensitiveContains(name) }.map(\.displayName)
        throw CLIError(message: "no machine called “\(name)”."
                       + (close.isEmpty ? " See `terrarium list`." : " Did you mean: \(close.joined(separator: ", "))?"))
    }

    static func state(of m: MachineBundle) -> String {
        if m.runningOwnerPID() != nil { return "running" }
        if FileManager.default.fileExists(atPath: m.stateURL.path) { return "suspended" }
        return "stopped"
    }

    private static func kindName(_ c: MachineConfig) -> String {
        switch c.kind {
        case .macOS: return "macOS"
        case .container: return "container"
        case .linux: return DistroBrand.of(c)?.name ?? "Linux"
        }
    }

    /// The machine's address on the shared network while it runs.
    static func address(of m: MachineBundle) -> String? {
        guard m.config.kind != .container, m.runningOwnerPID() != nil,
              NetworkMode(m.config.network) == .shared else { return nil }
        return Networking.ipAddress(forMAC: m.config.macAddress)
    }

    /// Re-reads config.json (a first start writes the MAC address).
    private static func reloaded(_ m: MachineBundle) -> MachineBundle { (try? MachineBundle(url: m.url)) ?? m }

    // MARK: Helpers

    /// Opens the machine in a new Terrarium instance, without taking focus.
    private static func launch(_ m: MachineBundle) throws {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        MachineLauncher.launch(m, app: appURL, activates: false) { error in
            failure = error
            done.signal()
        }
        done.wait()
        if let failure { throw CLIError(message: "couldn’t start Terrarium: \(failure.localizedDescription)") }
    }

    /// The Terrarium.app this executable belongs to, even when run through a symlink.
    static var appURL: URL {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let exe = proc_pidpath(getpid(), &buf, UInt32(buf.count)) > 0
            ? URL(fileURLWithPath: String(cString: buf))
            : URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        return exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 1)
        }
        return condition()
    }

    static func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

    // MARK: Installing the tool

    static let toolPath = "/usr/local/bin/terrarium"

    /// Terrarium ▸ Install Command Line Tool…: links /usr/local/bin/terrarium to
    /// this executable, asking for an administrator password if needed.
    static func installTool() {
        let exe = appURL.appendingPathComponent("Contents/MacOS/Terrarium").path
        let alert = NSAlert()
        let fm = FileManager.default
        do {
            if let existing = try? fm.destinationOfSymbolicLink(atPath: toolPath), existing == exe {
                // already installed
            } else if fm.isWritableFile(atPath: "/usr/local/bin") {
                try? fm.removeItem(atPath: toolPath)
                try fm.createSymbolicLink(atPath: toolPath, withDestinationPath: exe)
            } else {
                func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
                let shell = "mkdir -p /usr/local/bin && ln -sfn \(q(exe)) \(q(toolPath))"
                let script = "do shell script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
                var error: NSDictionary?
                NSAppleScript(source: script)?.executeAndReturnError(&error)
                if let error {
                    if (error[NSAppleScript.errorNumber] as? Int) == -128 { return }   // cancelled
                    throw CLIError(message: error[NSAppleScript.errorMessage] as? String ?? "The link couldn’t be created.")
                }
            }
            alert.messageText = "The terrarium command is installed"
            alert.informativeText = "In Terminal, try: terrarium list\n\nIt links \(toolPath) to this copy of Terrarium. If you move the app, install it again."
        } catch {
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t install the terrarium command"
            alert.informativeText = (error as? CLIError)?.message ?? error.localizedDescription
        }
        NSApp.activate()
        alert.runModal()
    }
}
