import AppKit

/// Terrarium's process model: one machine per process.
///
/// Double-clicking a machine in Finder sends an open event to a running Terrarium.
/// If that process is already running a different machine, it starts a fresh
/// instance of Terrarium for the new one, so every running machine has its own
/// Dock icon (showing its screen), its own windows and its own Cmd-Tab entry.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var session: MachineSession?
    private var preview: DockPreview?
    private var creator: NewMachineWindowController?
    private var handledOpen = false
    private let machineMenu = NSMenu(title: "Machine")

    func applicationWillFinishLaunching(_ notification: Notification) {
        buildMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `Terrarium --open /path/to/Machine.terrarium` (handy from Terminal).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
            open(URL(fileURLWithPath: args[i + 1]))
        }
        // Give a Finder open event a moment to arrive before offering "New Machine".
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if !self.handledOpen && self.session == nil { self.showCreator() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func open(_ url: URL) {
        handledOpen = true
        // An installer opened from Finder starts the new-VM wizard.
        if ["iso", "ipsw"].contains(url.pathExtension.lowercased()) {
            showCreator(installer: url)
            return
        }
        let bundle: MachineBundle
        do { bundle = try MachineBundle(url: url) } catch {
            NSAlert(error: error).runModal()
            quitIfIdle()
            return
        }

        // Already running somewhere? Bring that process forward.
        if let pid = bundle.runningOwnerPID() {
            if pid == getpid() { session?.window.makeKeyAndOrderFront(nil); NSApp.activate() }
            else { NSRunningApplication(processIdentifier: pid)?.activate(); quitIfIdle() }
            return
        }

        // This process already hosts a machine: give the new one its own process.
        if session != nil {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.createsNewApplicationInstance = true
            cfg.activates = true
            NSWorkspace.shared.open([bundle.url], withApplicationAt: Bundle.main.bundleURL, configuration: cfg)
            return
        }

        guard bundle.acquireLock() else { return }
        creator?.close()
        creator = nil
        run(bundle)
    }

    private func run(_ bundle: MachineBundle) {
        let s: MachineSession = bundle.config.kind == .container
            ? ContainerSession(bundle: bundle)
            : VMSession(bundle: bundle)
        session = s
        let preview = DockPreview(session: s)
        self.preview = preview
        s.onStateChange = { [weak preview] st in preview?.setState(st) }
        s.onFinished = { [weak self] keepOpen in
            guard let self else { return }
            self.preview?.refresh()
            self.preview?.stampFinderIcon()
            if !keepOpen { NSApp.terminate(nil) }
        }
        s.start()
        preview.start()
        NSApp.activate()
    }

    private func quitIfIdle() {
        if session == nil && creator == nil { NSApp.terminate(nil) }
    }

    func showCreator(installer: URL? = nil) {
        if creator == nil {
            creator = NewMachineWindowController { [weak self] url in
                self?.creator = nil
                self?.open(url)
            } onCancel: { [weak self] in
                self?.creator = nil
            }
        }
        if let installer { creator?.prefill(installer: installer) }
        creator?.showWindow(nil)
        NSApp.activate()
    }

    @objc func newMachine(_ sender: Any?) { showCreator() }

    @objc func showInFinder(_ sender: Any?) {
        guard let url = session?.bundle.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func showMachineWindow(_ sender: Any?) {
        session?.window.makeKeyAndOrderFront(nil)
    }

    // MARK: - App lifecycle

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let session { session.window.makeKeyAndOrderFront(nil) } else { showCreator() }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        session == nil    // a running machine keeps the app alive with its window closed
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        session.prepareToQuit { [weak self] in
            self?.preview?.stampFinderIcon()
            session.bundle.releaseLock()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Menus

    private func buildMainMenu() {
        let main = NSMenu()
        let appName = "Terrarium"

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New Machine…", action: #selector(newMachine(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Show in Finder", action: #selector(showInFinder(_:)), keyEquivalent: "r")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let machineItem = NSMenuItem()
        machineMenu.delegate = self
        machineItem.submenu = machineMenu
        main.addItem(machineItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let fs = windowMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.command, .control]
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Show Machine", action: #selector(showMachineWindow(_:)), keyEquivalent: "0")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    /// The Machine menu (and the Dock menu) are rebuilt from the session each time.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let session else {
            menu.addItem(withTitle: "New Machine…", action: #selector(newMachine(_:)), keyEquivalent: "")
            return
        }
        for item in session.machineMenuItems() { menu.addItem(item) }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let session else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Machine", action: #selector(showMachineWindow(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        for item in session.machineMenuItems() { item.keyEquivalent = ""; menu.addItem(item) }
        return menu
    }
}
