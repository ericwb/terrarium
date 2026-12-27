import AppKit

/// Terrarium's process model: one machine per process.
///
/// Double-clicking a machine in Finder sends an open event to a running Terrarium.
/// If that process is already running a different machine, it starts a fresh
/// instance of Terrarium for the new one, so every running machine has its own
/// Dock icon (showing its screen), its own windows and its own Cmd-Tab entry.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var session: MachineSession?
    private var preview: DockPreview?
    private var creator: NewMachineWindowController?
    private var settings: [URL: SettingsWindowController] = [:]
    private var handledOpen = false
    private let machineMenu = NSMenu(title: "Machine")

    func applicationWillFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        NSApp.servicesProvider = self   // Finder ▸ Services ▸ Terrarium Machine Settings
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `Terrarium --open /path/to/Machine.terra` (handy from Terminal).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
            open(URL(fileURLWithPath: args[i + 1]))
        }
        if let i = args.firstIndex(of: "--settings"), i + 1 < args.count {
            showSettings(for: URL(fileURLWithPath: args[i + 1]))
        }
        UpdateChecker.checkAtLaunch()
        // `terrarium stop/suspend <machine>`, addressed by machine id.
        DistributedNotificationCenter.default().addObserver(forName: RemoteAction.notification, object: nil, queue: .main) { [weak self] n in
            let object = n.object as? String
            MainActor.assumeIsolated {
                guard let (action, id) = RemoteAction.parse(object), let session = self?.session,
                      session.bundle.config.id == id else { return }
                session.perform(action)
            }
        }
        // `terrarium snapshot`, answered in two steps: begun, then how it went.
        DistributedNotificationCenter.default().addObserver(forName: SnapshotRequest.notification, object: nil, queue: .main) { [weak self] n in
            guard let request = SnapshotRequest.from(n) else { return }
            MainActor.assumeIsolated {
                guard let session = self?.session as? VMSession, session.bundle.config.id == request.machine else { return }
                SnapshotRequest.Reply(request: request.id, finished: false).post(as: SnapshotRequest.Reply.notification)
                session.perform(request) { error in
                    SnapshotRequest.Reply(request: request.id, finished: true, error: error?.localizedDescription)
                        .post(as: SnapshotRequest.Reply.notification)
                }
            }
        }
        // Give a Finder open event a moment to arrive before offering "New Machine".
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if !self.handledOpen && self.session == nil { self.showCreator() }
        }
    }

    @objc func checkForUpdates(_ sender: Any?) { UpdateChecker.checkNow() }

    @objc func installCommandLineTool(_ sender: Any?) { TerrariumCLI.installTool() }

    @objc func toggleAutomaticUpdateChecks(_ sender: Any?) { UpdateChecker.automatic.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAutomaticUpdateChecks(_:)) { item.state = UpdateChecker.automatic ? .on : .off }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func open(_ url: URL) {
        handledOpen = true
        // An installer opened from Finder starts the new-VM wizard.
        if url.pathExtension.lowercased() == "ipsw", !Host.isAppleSilicon {
            let alert = NSAlert()
            alert.messageText = "macOS virtual machines need Apple silicon"
            alert.informativeText = "This Mac can run x86_64 Linux virtual machines from an .iso installer."
            alert.runModal()
            quitIfIdle()
            return
        }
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
        if bundle.runningOwnerPID() == nil { bundle.renewIdentityIfCopied() }

        // ⌥-double-click: change settings instead of starting.
        if NSEvent.modifierFlags.contains(.option) {
            showSettings(for: bundle.url)
            return
        }

        // Already running somewhere? Bring that process forward.
        if let pid = bundle.runningOwnerPID() {
            if pid == getpid() {
                (settings[bundle.url]?.window ?? session?.window)?.makeKeyAndOrderFront(nil)
                NSApp.activate()
            }
            else { NSRunningApplication(processIdentifier: pid)?.activate(); quitIfIdle() }
            return
        }

        // Every machine gets a process of its own, named after it in the Dock.
        if session == nil, CommandLine.arguments.contains(MachineLauncher.flag) {
            start(bundle)
            return
        }
        MachineLauncher.launch(bundle, app: TerrariumCLI.appURL, activates: true) { error in
            DispatchQueue.main.async {
                if let error {
                    Log.info("\(bundle.displayName): no process of its own: \(error)")
                    if self.session == nil { self.start(bundle) } else { NSAlert(error: error).runModal() }
                } else {
                    self.quitIfIdle()
                }
            }
        }
    }

    private func start(_ bundle: MachineBundle) {
        guard bundle.acquireLock() else { quitIfIdle(); return }
        creator?.close()
        creator = nil
        run(bundle)
    }

    private func run(_ bundle: MachineBundle) {
        let s: MachineSession = bundle.config.kind == .container
            ? ContainerSession(bundle: bundle)
            : VMSession(bundle: bundle)
        session = s
        DockName.set(bundle.displayName)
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
        if session == nil && creator == nil && settings.isEmpty { NSApp.terminate(nil) }
    }

    // MARK: - Settings

    func showSettings(for url: URL) {
        let url = url.standardizedFileURL
        handledOpen = true
        if let existing = settings[url] { existing.showWindow(nil); NSApp.activate(); return }
        if let session, session.bundle.url == url {
            present(SettingsWindowController(bundle: session.bundle, session: session), for: url, lock: nil)
            return
        }
        let bundle: MachineBundle
        do { bundle = try MachineBundle(url: url) } catch { NSAlert(error: error).runModal(); quitIfIdle(); return }
        if bundle.runningOwnerPID() == nil { bundle.renewIdentityIfCopied() }
        if let pid = bundle.runningOwnerPID(), pid != getpid() {
            // Running in another Terrarium: its own Machine ▸ Settings… applies changes live.
            NSRunningApplication(processIdentifier: pid)?.activate()
            let alert = NSAlert()
            alert.messageText = "“\(bundle.displayName)” is running"
            alert.informativeText = "Use Machine ▸ Settings… (⌘,) in its window to change its settings."
            alert.runModal()
            quitIfIdle()
            return
        }
        // Hold the machine's lock while editing so it can't start underneath us.
        guard bundle.acquireLock() else { return }
        present(SettingsWindowController(bundle: bundle, session: nil), for: url, lock: bundle)
    }

    private func present(_ c: SettingsWindowController, for url: URL, lock: MachineBundle?) {
        settings[url] = c
        c.onClose = { [weak self] in
            lock?.releaseLock()
            self?.settings[url] = nil
            DispatchQueue.main.async { self?.quitIfIdle() }
        }
        c.showWindow(nil)
        NSApp.activate()
    }

    /// ⌘, : this machine's settings, or pick a machine when none is running here.
    @objc func openMachineSettings(_ sender: Any?) {
        if let session { showSettings(for: session.bundle.url); return }
        chooseMachineForSettings(sender)
    }

    @objc func chooseMachineForSettings(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [TerrariumType.machine]
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Machines")
        panel.message = "Choose a machine to change its settings."
        if panel.runModal() == .OK, let url = panel.url { showSettings(for: url) }
    }

    /// Services entry point (NSServices in Info.plist).
    @objc func machineSettings(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        for url in urls { showSettings(for: url) }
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
            MachineLauncher.removeAlias(id: session.bundle.config.id)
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
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates Automatically", action: #selector(toggleAutomaticUpdateChecks(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Install Command Line Tool…", action: #selector(installCommandLineTool(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openMachineSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(services)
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
        fileMenu.addItem(withTitle: "Machine Settings…", action: #selector(openMachineSettings(_:)), keyEquivalent: "")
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
        menu.addItem(withTitle: "Settings…", action: #selector(openMachineSettings(_:)), keyEquivalent: "")
        menu.addItem(.separator())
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
