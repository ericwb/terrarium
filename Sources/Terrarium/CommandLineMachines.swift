import AppKit

/// `terrarium ssh`, `new` and `snapshot`.
extension TerrariumCLI {
    // MARK: Options

    struct Options: Equatable {
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var rest: [String] = []
    }

    /// Options may come before or after the other arguments, as "--name x" or "--name=x".
    static func parse(_ args: [String], values: Set<String> = [], flags: Set<String> = []) throws -> Options {
        var out = Options(), i = 0
        while i < args.count {
            let a = args[i]
            i += 1
            guard a.hasPrefix("--"), a.count > 2 else { out.rest.append(a); continue }
            let parts = a.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if flags.contains(parts[0]), parts.count == 1 {
                out.flags.insert(parts[0])
            } else if values.contains(parts[0]) {
                if parts.count == 2 { out.values[parts[0]] = parts[1]; continue }
                guard i < args.count else { throw CLIError(message: "\(a) needs a value.", code: 64) }
                out.values[parts[0]] = args[i]
                i += 1
            } else {
                throw CLIError(message: "unknown option \(a). See `terrarium help`.", code: 64)
            }
        }
        return out
    }

    // MARK: ssh

    /// "[--user name] machine [command…]". Everything after the machine is the guest's.
    static func parseSSH(_ args: [String]) throws -> (user: String?, machine: String, command: [String]) {
        let i = args.indices.first { i in
            !args[i].hasPrefix("--") && !(i > 0 && args[i - 1] == "--user")
        }
        guard let i else { throw CLIError(message: "which machine? See `terrarium list`.", code: 64) }
        let user = try parse(Array(args[..<i]), values: ["user"]).values["user"]
        var command = Array(args[(i + 1)...])
        if command.first == "--" { command.removeFirst() }
        return (user, args[i], command)
    }

    static func ssh(_ args: [String]) throws -> Int32 {
        let (user, name, command) = try parseSSH(args)
        let m = try machine(named: [name])
        guard m.config.kind != .container else {
            throw CLIError(message: "\(m.displayName) is a container: its window is its terminal.")
        }
        guard NetworkMode(m.config.network) == .shared else {
            throw CLIError(message: "\(m.displayName) isn’t on the shared network, so Terrarium doesn’t know its address.")
        }
        guard m.runningOwnerPID() != nil else {
            throw CLIError(message: "\(m.displayName) isn’t running. Start it with: terrarium start \"\(m.displayName)\" --wait")
        }
        guard let account = user ?? CloudInit.user(inSeed: m.file("seed.iso")) else {
            throw CLIError(message: "Terrarium doesn’t know the account on \(m.displayName). Name it with --user, before the machine.", code: 64)
        }
        guard let ip = address(of: m) else { throw CLIError(message: "\(m.displayName) has no IP address yet.") }
        try FileManager.default.createDirectory(at: TerminalLogin.knownHosts.deletingLastPathComponent(), withIntermediateDirectories: true)
        var argv = ["ssh"]
        // So that sudo, top and the like work as commands typed at a terminal.
        if !command.isEmpty, isatty(0) == 1, isatty(1) == 1 { argv.append("-t") }
        // One try a second: a machine that just got its address may not take logins yet.
        argv += ["-o", "ConnectionAttempts=30", "-o", "LogLevel=ERROR"]   // no notice about new host keys
        argv += TerminalLogin.arguments(user: account, ip: ip, machineID: m.config.id,
                                        keys: TerminalLogin.keyFiles(), knownHosts: TerminalLogin.knownHosts.path) + command
        var c: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) }
        c.append(nil)
        execv("/usr/bin/ssh", c)   // replaces this process: keys, signals and exit code are ssh's
        throw CLIError(message: "couldn’t run ssh: \(String(cString: strerror(errno)))")
    }

    // MARK: new

    /// The ready-made systems `terrarium new` makes. A runner needs a GitHub token: that's for the window.
    static var newImages: [CloudImage] { CloudImage.available.filter { $0.role == .plain } }

    /// By id ("debian-13") or its beginning ("debian"; the newest comes first).
    static func image(named name: String) -> CloudImage? {
        let q = name.lowercased()
        return newImages.first { $0.id == q } ?? newImages.first { $0.id.hasPrefix(q + "-") }
    }

    static func new(_ args: [String]) throws -> Int32 {
        let o = try parse(args, values: ["name", "user", "desktop", "cpus", "memory", "disk", "container", "ports", "command"],
                          flags: ["list", "share-home", "password-stdin", "start", "wait"])
        let list = newImages.map { i in
            let desktops = Desktop.available(for: i).map(\.rawValue)
            return "  " + i.id.padding(toLength: 22, withPad: " ", startingAt: 0) + i.shortName
                + (desktops.isEmpty ? "" : "  (desktop: \(desktops.joined(separator: ", ")))")
        }.joined(separator: "\n")
        if o.flags.contains("list") { print(list); return 0 }

        let m = try newModel(o, list: list)
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Machines/\(m.name).\(TerrariumType.fileExtension)")
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError(message: "there’s already a machine called “\(m.name)”. Choose another --name.")
        }
        if m.kind == .linux {
            m.password = try newPassword(stdin: o.flags.contains("password-stdin"))
            m.confirmPassword = m.password
            if let problem = m.accountProblem { throw CLIError(message: problem, code: 64) }
            if m.passwordStatus == .weak { err("Weak password: it’s under eight characters or contains the user name.") }
        }
        DistroBrand.logoDirectory = appURL.appendingPathComponent("Contents/Resources/Logos")   // also when run through the link
        let bundle = try MachineCreator.create(m, at: url)
        let wait = o.flags.contains("wait")
        if wait { err("Created \(bundle.url.path)") } else { print(bundle.url.path) }   // --wait: stdout is just the IP
        guard wait || o.flags.contains("start") else { return 0 }
        return try start([bundle.url.path] + (wait ? ["--wait"] : []))
    }

    /// Fills in the New Machine window's model, so names and sizes get the same defaults.
    static func newModel(_ o: Options, list: String = "") throws -> NewMachineModel {
        func bad(_ s: String) -> CLIError { CLIError(message: s, code: 64) }
        let m = NewMachineModel()
        let linuxOnly = ["user", "desktop", "disk"].filter { o.values[$0] != nil } + (o.flags.contains("password-stdin") ? ["password-stdin"] : [])
        if let container = o.values["container"] {
            guard o.rest.isEmpty else { throw bad("choose either a system or --container, not both.") }
            guard linuxOnly.isEmpty else { throw bad("--\(linuxOnly[0]) isn’t for containers.") }
            guard !container.trimmingCharacters(in: .whitespaces).isEmpty else { throw bad("--container needs an image, such as nginx:latest.") }
            m.kind = .container
            m.image = container
            m.command = o.values["command"] ?? ""
            m.ports = o.values["ports"] ?? ""
        } else {
            guard let name = o.rest.first else { throw bad("which system? Choose one:\n\(list)") }
            guard o.rest.count == 1 else { throw bad("unexpected “\(o.rest[1])”. Put names with spaces in quotes.") }
            guard let image = image(named: name) else { throw bad("no ready-made system called “\(name)”. Choose one:\n\(list)") }
            if let only = ["ports", "command"].first(where: { o.values[$0] != nil }) { throw bad("--\(only) is only for containers.") }
            m.choose(image)
            if let d = o.values["desktop"] {
                guard let desktop = Desktop(rawValue: d.lowercased()), m.desktops.contains(desktop) else {
                    throw bad(m.desktops.isEmpty ? "\(image.shortName) has no desktop to choose."
                              : "no desktop called “\(d)”. Choose \(m.desktops.map(\.rawValue).joined(separator: " or ")).")
                }
                m.desktop = desktop
            }
            if let user = o.values["user"] { m.user = user }
            guard CloudInit.isValidUser(m.user) else { throw bad("“\(m.user)” can’t be a user name. Use lower-case letters, digits, - and _ (and not a system account).") }
        }
        func size(_ option: String, _ range: ClosedRange<Int>, _ unit: String) throws -> Int? {
            guard let text = o.values[option] else { return nil }
            guard let n = Int(text), range.contains(n) else {
                throw bad("--\(option) takes a number from \(range.lowerBound) to \(range.upperBound)\(unit).")
            }
            return n
        }
        if let n = try size("cpus", 1...SizeChoices.hostCPUs, "") { m.cpus = n }
        if let n = try size("memory", 1...SizeChoices.hostMemoryGiB, " (GB)") { m.memoryGiB = n }
        if let n = try size("disk", 8...max(8, SizeChoices.driveGiB()), " (GB)") { m.diskGiB = n }
        m.shareHome = o.flags.contains("share-home")
        if let name = o.values["name"]?.trimmingCharacters(in: .whitespaces) {
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains(where: { "/:\n".contains($0) }) else {
                throw bad("“\(name)” can’t be a machine’s name.")
            }
            m.name = name
        }
        return m
    }

    /// Never an argument: other programs can see those, and shells remember them.
    private static func newPassword(stdin: Bool) throws -> String {
        if stdin { return readLine() ?? "" }
        guard isatty(0) == 1 else { throw CLIError(message: "no terminal to ask for the password on. Use --password-stdin.", code: 64) }
        let first = String(cString: getpass("Password for login and sudo: "))
        guard first.count >= NewMachineModel.minimumPassword else {
            throw CLIError(message: NewMachineModel.PasswordStatus.short.rawValue + ".", code: 64)
        }
        guard String(cString: getpass("Verify: ")) == first else {
            throw CLIError(message: NewMachineModel.PasswordStatus.different.rawValue + ".", code: 64)
        }
        return first
    }

    // MARK: snapshot

    static func snapshot(_ args: [String]) throws -> Int32 {
        let o = try parse(args, flags: ["discard-current"])
        let verbs = ["list": 2...2, "take": 2...3, "restore": 3...3, "delete": 3...3]
        guard let verb = o.rest.first, let counts = verbs[verb] else {
            throw CLIError(message: "use: terrarium snapshot list|take|restore|delete <machine> [snapshot]", code: 64)
        }
        guard counts.contains(o.rest.count) else {
            throw CLIError(message: "use: terrarium snapshot \(verb) <machine>\(verb == "list" ? "" : verb == "take" ? " [name]" : " <snapshot>")"
                           + "\nPut names with spaces in quotes.", code: 64)
        }
        if o.flags.contains("discard-current"), verb != "restore" {
            throw CLIError(message: "--discard-current is only for restore.", code: 64)
        }
        let m = try machine(named: [o.rest[1]]), store = SnapshotStore(machine: m.url)
        if m.config.kind == .container { throw CLIError(message: "\(m.displayName) is a container: they have no snapshots.") }
        switch verb {
        case "list":
            let all = store.all()
            if all.isEmpty { err("\(m.displayName) has no snapshots."); return 0 }
            for s in all {
                print(s.id.prefix(8), s.date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
                        .time(includingFractionalSeconds: false).timeSeparator(.colon).dateTimeSeparator(.space)),
                      store.hasMemory(s) ? "memory" : "disk  ", s.name, separator: "  ")
            }
        case "take":
            let name = (o.rest.count > 2 ? o.rest[2] : "").trimmingCharacters(in: .whitespacesAndNewlines)
            try change(m, .init(machine: m.config.id, action: .take, name: name.isEmpty ? "Snapshot \(store.all().count + 1)" : name))
            print("Took a snapshot of \(m.displayName).")
        case "restore":
            let s = try find(o.rest[2], in: store.all())
            let save = !o.flags.contains("discard-current")
            try change(m, .init(machine: m.config.id, action: .goBack, snapshot: s.id, savingCurrent: save))
            print("\(m.displayName) is back at “\(s.name)”." + (save ? " How it was is saved as another snapshot." : ""))
        default:
            let s = try find(o.rest[2], in: store.all())
            try store.delete(s.id)
            print("Deleted “\(s.name)”.")
        }
        return 0
    }

    /// By name (any case) or the beginning of its id.
    static func find(_ name: String, in all: [Snapshot]) throws -> Snapshot {
        var matches = all.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if matches.isEmpty, name.count >= 4 { matches = all.filter { $0.id.lowercased().hasPrefix(name.lowercased()) } }
        if matches.count == 1 { return matches[0] }
        throw CLIError(message: matches.isEmpty ? "no snapshot called “\(name)”. See `terrarium snapshot list`."
                       : "several snapshots are called “\(name)”; use the id from `terrarium snapshot list`.")
    }

    private static func change(_ m: MachineBundle, _ r: SnapshotRequest) throws {
        if let pid = m.runningOwnerPID() { return try ask(m, pid, r) }
        // Not running: hold its lock, so it can't start underneath us.
        guard m.acquireLock() else { throw CLIError(message: "\(m.displayName) is in use.") }
        defer { m.releaseLock() }
        try changeStopped(m, r)
    }

    static func changeStopped(_ m: MachineBundle, _ r: SnapshotRequest) throws {
        let store = SnapshotStore(machine: m.url)
        if try store.finishRestoring() { m.config = try MachineBundle(url: m.url).config }
        if let problem = m.snapshotProblem { throw CLIError(message: problem) }
        func take(_ name: String) throws {
            let s = Snapshot(name: name)
            do {
                try store.begin(s)
                try store.finish(s, config: m.config, withSavedMemory: true)
            } catch {
                try? store.delete(s.id)
                throw error
            }
        }
        switch r.action {
        case .take: try take(r.name ?? "Snapshot")
        case .goBack:
            guard let s = store.all().first(where: { $0.id == r.snapshot }) else { throw CLIError(message: "that snapshot is gone.") }
            if r.savingCurrent { try take("Before going back to \(s.name)") }
            m.config = try store.restore(s, current: m.config)
        }
    }

    /// Has the Terrarium that runs the machine do it, and waits.
    private static func ask(_ m: MachineBundle, _ pid: pid_t, _ r: SnapshotRequest) throws {
        nonisolated(unsafe) var began = false, reply: SnapshotRequest.Reply?
        let token = DistributedNotificationCenter.default().addObserver(forName: SnapshotRequest.Reply.notification, object: nil, queue: nil) { n in
            guard let got = SnapshotRequest.Reply.from(n), got.request == r.id else { return }
            began = true
            if got.finished { reply = got }
        }
        defer { DistributedNotificationCenter.default().removeObserver(token) }
        r.post(as: SnapshotRequest.notification)
        let start = Date()
        while reply == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if reply != nil { break }
            if kill(pid, 0) != 0 { throw CLIError(message: "\(m.displayName) stopped before the snapshot was done.") }
            let waited = Date().timeIntervalSince(start)
            if !began, waited > 15 {
                throw CLIError(message: "\(m.displayName)’s window doesn’t answer. If it was opened by an older Terrarium, quit it and start it again.", code: 2)
            }
            if waited > 900 { throw CLIError(message: "\(m.displayName) is still busy after 15 minutes.", code: 2) }
        }
        if let error = reply?.error { throw CLIError(message: error) }
    }
}

extension MachineBundle {
    /// Why no snapshot can be taken or restored now (nil when it can).
    var snapshotProblem: String? {
        if config.kind == .container { return "\(displayName) is a container: they have no snapshots." }
        if config.kind == .macOS || config.cloudImage != nil, config.installed != true { return "\(displayName) hasn’t been set up yet. Start it first." }
        if config.desktop != nil, config.desktopSetUp != true { return "\(displayName) is still installing its desktop." }
        return nil
    }
}
