import AppKit
import SwiftTerm

/// Runs a Linux container with Apple's `container` runtime and shows its
/// console in a native terminal window.
@MainActor
final class ContainerSession: NSObject, MachineSession, LocalProcessTerminalViewDelegate, NSWindowDelegate {
    let bundle: MachineBundle
    let window: NSWindow
    private(set) var state: SessionState = .preparing { didSet { onStateChange?(state) } }
    var onStateChange: ((SessionState) -> Void)?
    var onFinished: ((Bool) -> Void)?

    private let terminal: LocalProcessTerminalView
    private var startedAt = Date()
    private var quitting = false
    private var quitDone: (() -> Void)?
    private let cli: String?

    /// Stable runtime name for this bundle's container.
    var containerName: String { "terrarium-" + bundle.config.id.prefix(8).lowercased() }

    init(bundle: MachineBundle) {
        self.bundle = bundle
        cli = ["/usr/local/bin/container", "/opt/homebrew/bin/container"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 820, height: 520))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 520),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = bundle.displayName
        window.representedURL = bundle.url
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = terminal
        window.tabbingMode = .disallowed
        window.setFrameAutosaveName("Terrarium-\(bundle.config.id)")
        if !window.setFrameUsingName(window.frameAutosaveName) { window.center() }

        terminal.processDelegate = self
        terminal.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        terminal.nativeBackgroundColor = NSColor(white: 0.08, alpha: 1)
        terminal.nativeForegroundColor = NSColor(white: 0.92, alpha: 1)
        terminal.caretColor = .systemGreen
    }

    func start() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(terminal)
        guard let cli else {
            terminal.feed(text: "Terrarium runs containers with Apple’s `container` tool, which isn’t installed.\r\n"
                + "Get it from https://github.com/apple/container/releases and double-click this machine again.\r\n")
            state = .stopped
            return
        }
        startedAt = Date()
        state = .preparing
        terminal.startProcess(executable: "/bin/sh", args: ["-c", bootScript(cli: cli)],
                              environment: environment(), execName: "sh")
        // `container start` attaches once the machine is up; call it running then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.state == .preparing { self?.state = .running }
        }
    }

    private func environment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        return env.map { "\($0.key)=\($0.value)" }
    }

    /// Start the runtime if needed, create the container on first run, attach.
    /// Running it as a script in the terminal means pulls and errors show up
    /// right in the window.
    private func bootScript(cli: String) -> String {
        let c = bundle.config
        var create = [cli, "create", "--name", containerName, "-t", "-i",
                      "--label", "terrarium.bundle=\(bundle.url.path)",
                      "--cpus", "\(c.cpus)", "--memory", "\(c.memoryMiB)M"]
        for p in c.ports ?? [] { create += ["--publish", p] }
        for e in c.env ?? [] { create += ["--env", e] }
        for v in c.volumes ?? [] { create += ["--volume", v] }
        create.append(c.image ?? "alpine:latest")
        create += c.command ?? []

        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let C = q(cli), N = q(containerName)
        return """
        if ! \(C) system status >/dev/null 2>&1; then
          printf '\\033[2mStarting the container system…\\033[0m\\r\\n'
          \(C) system start --enable-kernel-install || exit 1
        fi
        if ! \(C) inspect \(N) 2>/dev/null | grep -q '"id"'; then
          printf '\\033[2mCreating %s from %s…\\033[0m\\r\\n' \(N) \(q(c.image ?? "alpine:latest"))
          \(create.map(q).joined(separator: " ")) >/dev/null || exit 1
        fi
        exec \(C) start --attach --interactive \(N)
        """
    }

    // MARK: - Terminal delegate

    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            self.state = .stopped
            if self.quitting { self.quitDone?(); self.quitDone = nil; return }
            // An early failure keeps the window open so the error stays readable.
            let failedEarly = (exitCode ?? 0) != 0 && Date().timeIntervalSince(self.startedAt) < 10
            if failedEarly {
                self.terminal.feed(text: "\r\n\u{1b}[31m[\(self.bundle.displayName) stopped — exit \(exitCode ?? -1)]\u{1b}[0m\r\n")
                self.window.subtitle = "Stopped"
            }
            self.onFinished?(failedEarly)
        }
    }

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        Task { @MainActor in self.window.subtitle = title }
    }
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    // MARK: - Window & controls

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window.orderOut(nil)    // keeps running in the Dock
        return false
    }

    func prepareToQuit(_ done: @escaping () -> Void) {
        guard state == .running || state == .preparing, let cli else { done(); return }
        quitting = true
        quitDone = done
        state = .stopping
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["stop", containerName]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            self?.quitDone?(); self?.quitDone = nil
        }
    }

    func machineMenuItems() -> [NSMenuItem] {
        [
            NSMenuItem(title: "Stop", enabled: state == .running) { NSApp.terminate(nil) },
            NSMenuItem(title: "Recreate Container…", enabled: cli != nil) { [weak self] in self?.recreate() },
        ]
    }

    /// Throws away the container's filesystem and builds it again from config.json.
    private func recreate() {
        let alert = NSAlert()
        alert.messageText = "Recreate “\(bundle.displayName)”?"
        alert.informativeText = "Changes made inside the container are lost. Its image, ports and volumes are read again from config.json."
        alert.addButton(withTitle: "Recreate")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self, let cli = self.cli else { return }
            self.quitting = true
            self.quitDone = { [weak self] in
                guard let self else { return }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: cli)
                p.arguments = ["delete", "--force", self.containerName]
                try? p.run(); p.waitUntilExit()
                self.quitting = false
                self.terminal.feed(text: "\u{1b}c")
                self.start()
            }
            if self.terminal.process.running {
                self.terminal.process.terminate()
            } else {
                self.quitDone?(); self.quitDone = nil
            }
        }
    }

    func snapshot() -> CGImage? {
        guard terminal.bounds.width > 0,
              let rep = terminal.bitmapImageRepForCachingDisplay(in: terminal.bounds) else { return nil }
        terminal.cacheDisplay(in: terminal.bounds, to: rep)
        return rep.cgImage
    }
}
