import AppKit
import SwiftUI
import Virtualization

@MainActor
final class VMSession: NSObject, MachineSession, VZVirtualMachineDelegate, NSWindowDelegate {
    let bundle: MachineBundle
    let window: NSWindow
    private(set) var state: SessionState = .preparing { didSet { onStateChange?(state) } }
    var onStateChange: ((SessionState) -> Void)?
    var onFinished: ((Bool) -> Void)?

    private var vm: VZVirtualMachine?
    private var vmConfig: VZVirtualMachineConfiguration?
    private let vmView = DropVMView()
    /// Whether the running configuration shares the "dropped" folder. Machines
    /// suspended by older builds resume without it (their hardware must match).
    private var sharesDropped = false
    private var resumingWithoutDropped = false
    private let progress = ProgressModel()
    /// Covers the guest's console while its first boot installs a desktop.
    private var setupOverlay: NSView?
    private var setupPipe: Pipe?
    private var lastSetupMessage = Date()
    private var setupWatchdog: Task<Void, Never>?
    private var setupActivity: NSObjectProtocol?
    private var stateObservation: NSKeyValueObservation?
    private var quitting = false
    private var restarting = false
    private var snapshots: SnapshotStore { SnapshotStore(machine: bundle.url) }
    /// Taking a snapshot or going back to one. The machine can't quit meanwhile.
    private var snapshotWork: Task<Void, Never>?
    /// The installer the running VM was configured with at boot. Resume must
    /// rebuild exactly this configuration; the live state can differ (eject).
    private var bootInstaller: String?
    /// Booted with the pre-USB-controller layout (state saved by an older
    /// build); the installer then can't be ejected live.
    private var legacyLayout = false
    /// What is plugged into the USB controller right now.
    private var attachedInstaller: String?
    private let grabber = ScreenGrabber()

    init(bundle: MachineBundle) {
        self.bundle = bundle
        VMSession.chooseDisplayIfNeeded(bundle)
        let size = VMSession.windowSize(bundle.config)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = bundle.displayName
        window.representedURL = bundle.url          // proxy icon in the title bar
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("Terrarium-\(bundle.config.id)")
        // Remember where the window was, but always open at the size that shows
        // the guest display unscaled.
        if window.setFrameUsingName(window.frameAutosaveName) {
            let top = window.frame.maxY
            window.setContentSize(size)
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
        } else { window.center() }
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        if bundle.config.kind != .macOS { window.contentAspectRatio = size }

        vmView.capturesSystemKeys = true
        vmView.onDrop = { [weak self] urls in self?.receiveDrop(urls) }
        // Live display resizing needs the Mac graphics device.
        vmView.automaticallyReconfiguresDisplay = bundle.config.kind == .macOS
        showProgress("Starting…")
    }

    /// Linux boots through Apple's EFI firmware, which only honours the
    /// scanout when it is one of its standard modes; any other size makes GRUB
    /// (and installers drawing on the boot framebuffer) fall back to a huge
    /// framebuffer, so text comes out tiny. Installers get 1024x768, installed
    /// systems 1280x800. The window scales the picture; the guest's own
    /// graphics driver can change resolution later as usual.
    static let linuxModes: [(Int, Int)] = [(1024, 768), (1280, 800)]

    static func displaySize(_ c: MachineConfig) -> (Int, Int) {
        displaySize(c, installer: c.installMedia)
    }

    static func displaySize(_ c: MachineConfig, installer: String?) -> (Int, Int) {
        if c.kind == .linux {
            if let w = c.displayWidth, let h = c.displayHeight, linuxModes.contains(where: { $0 == (w, h) }) {
                return (w, h)
            }
            return installer != nil ? (1024, 768) : (1280, 800)
        }
        return (c.displayWidth ?? 2560, c.displayHeight ?? 1600)
    }

    /// Picks a guest resolution that reads at normal size in a window filling
    /// about three quarters of the screen, and stores it in config.json. It
    /// must stay fixed afterwards: a suspended machine only restores into an
    /// identical configuration.
    static func chooseDisplayIfNeeded(_ bundle: MachineBundle) {
        // Linux uses fixed standard EFI modes (see `linuxModes`).
        guard bundle.config.kind == .macOS,
              bundle.config.displayWidth == nil || bundle.config.displayHeight == nil else { return }
        let screen = NSScreen.main
        let visible = screen?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        var w = visible.width * 0.75, h = w * 10 / 16
        if h > visible.height * 0.8 { h = visible.height * 0.8; w = h * 16 / 10 }
        let points = NSSize(width: (w / 8).rounded() * 8, height: (h / 8).rounded() * 8)

        switch bundle.config.kind {
        case .macOS:
            #if arch(arm64)
            // A Retina display matching the host screen's density.
            let d = screen.map { VZMacGraphicsDisplayConfiguration(for: $0, sizeInPoints: points) }
            bundle.config.displayWidth = d?.widthInPixels ?? Int(points.width * 2)
            bundle.config.displayHeight = d?.heightInPixels ?? Int(points.height * 2)
            bundle.config.displayPPI = d?.pixelsPerInch ?? 144
            #endif
        default:
            break
        }
        try? bundle.save()
    }

    /// The window size, in points, that shows the guest display unscaled.
    static func windowSize(_ c: MachineConfig) -> NSSize {
        let (w, h) = displaySize(c)
        // macOS guests: Retina pixels. Linux: enlarge the standard mode a little
        // so console and installer text read at a comfortable size.
        let scale: CGFloat = c.kind == .macOS ? (NSScreen.main?.backingScaleFactor ?? 2) : 0.8
        var size = NSSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale)
        let visible = NSScreen.main?.visibleFrame.size ?? size
        let fit = min(1, visible.width * 0.95 / size.width, visible.height * 0.95 / size.height)
        size = NSSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        return size
    }

    // MARK: - Lifecycle

    func start() {
        window.makeKeyAndOrderFront(nil)
        Task { await boot() }
    }

    private struct SavedBoot: Codable { var installer: String?; var dropped: Bool? }
    private var savedBootURL: URL { bundle.file("state.json") }

    private func boot() async {
        do {
            if try snapshots.finishRestoring() { bundle.config = try MachineBundle(url: bundle.url).config }
            if bundle.config.kind == .macOS && bundle.config.installed != true {
                try await installMacOS()
            }
            if bundle.config.kind == .linux, bundle.config.cloudImage != nil, bundle.config.installed != true {
                try await prepareCloudImage()
            }
            try bundle.growDiskIfNeeded()
            #if arch(arm64)   // save/restore needs Apple silicon
            if FileManager.default.fileExists(atPath: bundle.stateURL.path) {
                // Resume into the exact configuration the machine was saved with.
                var installer = bundle.config.installMedia
                var legacy = false
                if let d = try? Data(contentsOf: savedBootURL), let saved = try? JSONDecoder().decode(SavedBoot.self, from: d) {
                    installer = saved.installer
                    resumingWithoutDropped = saved.dropped != true
                } else {
                    legacy = true   // suspended by a build without the USB controller
                    resumingWithoutDropped = true
                }
                defer { resumingWithoutDropped = false }
                progress.phase = "Resuming…"
                // Saved machines never have a drive on the USB controller (the
                // framework can't restore one): we unplug it before saving.
                let vm = try makeVM(installer: installer, attachInstaller: legacy, legacy: legacy)
                do {
                    try await vm.restoreMachineStateFrom(url: bundle.stateURL)
                    try await vm.resume()
                    clearSavedState()
                    Log.info("\(bundle.displayName): resumed")
                    showScreen()
                    syncInstaller()
                    return
                } catch {
                    // Saved state no longer matches (config changed, OS update…): cold boot.
                    Log.info("restore failed, cold booting: \(error)")
                    clearSavedState()
                }
            }
            #endif
            let vm = try makeVM(installer: bundle.config.installMedia, legacy: false)
            try await vm.start()
            showScreen()
        } catch {
            fail(error)
        }
    }

    private func clearSavedState() {
        try? FileManager.default.removeItem(at: bundle.stateURL)
        try? FileManager.default.removeItem(at: savedBootURL)
    }

    // MARK: - Installer (hot-pluggable USB drive)

    /// Plugs in or pulls out the installer so the running VM matches
    /// config.installMedia, without a restart.
    private func syncInstaller() {
        guard #available(macOS 15, *) else { return }                     // macOS 14: next boot
        guard let vm, let usb = vm.usbControllers.first else { return }   // legacy layout: next boot
        let want = bundle.config.installMedia
        guard want != attachedInstaller else { return }
        Task {
            await detachInstaller()
            guard let want else { Log.info("\(bundle.displayName): installer ejected"); return }
            do {
                let dev = VZUSBMassStorageDevice(configuration: VZUSBMassStorageDeviceConfiguration(
                    attachment: try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: want), readOnly: true)))
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    usb.attach(device: dev) { err in if let err { c.resume(throwing: err) } else { c.resume() } }
                }
                attachedInstaller = want
                Log.info("\(bundle.displayName): installer attached")
            } catch {
                NSAlert(error: error).beginSheetModal(for: window) { _ in }
            }
        }
    }

    /// Unplugs everything on the USB controller (the installer).
    private func detachInstaller() async {
        guard #available(macOS 15, *), let usb = vm?.usbControllers.first else { return }
        for d in usb.usbDevices {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                usb.detach(device: d) { err in
                    if let err { Log.info("detach failed: \(err)") }
                    c.resume()
                }
            }
        }
        attachedInstaller = nil
    }

    private func setInstaller(_ path: String?) {
        bundle.config.installMedia = path
        try? bundle.save()
        syncInstaller()
    }

    private func chooseInstaller() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init("public.iso-image")!]
        panel.message = "Choose a disc image (.iso) to insert."
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            self.setInstaller(url.path)
        }
    }

    /// - installer: the installer this boot is configured around (sets the display mode).
    /// - attachInstaller: plug it into the USB controller at boot (false when restoring).
    private func makeVM(installer: String?, attachInstaller: Bool = true, legacy: Bool) throws -> VZVirtualMachine {
        // Reuse a live VM; build a fresh one after an install or a stop.
        if let vm, vm.state != .stopped && vm.state != .error { return vm }
        let config = try buildConfiguration(installer: installer, attachInstaller: attachInstaller, legacy: legacy)
        bootInstaller = installer
        legacyLayout = legacy
        attachedInstaller = attachInstaller ? installer : nil
        vmConfig = config
        let vm = VZVirtualMachine(configuration: config)
        vm.delegate = self
        vmView.virtualMachine = vm
        stateObservation = vm.observe(\.state, options: [.new]) { [weak self] vm, _ in
            DispatchQueue.main.async { self?.vmStateChanged(vm.state) }
        }
        self.vm = vm
        return vm
    }

    private func vmStateChanged(_ s: VZVirtualMachine.State) {
        switch s {
        case .running: state = .running
        case .paused, .pausing, .saving, .restoring, .resuming: state = .paused
        case .starting: state = .preparing
        case .stopping: state = .stopping
        case .stopped, .error: state = .stopped
        @unknown default: break
        }
        if snapshotWork == nil { window.subtitle = s == .paused ? "Paused" : "" }
    }

    private func showScreen() {
        window.contentView = vmView
        window.makeFirstResponder(vmView)
        grabber.attach(to: window, view: vmView)
        if bundle.config.desktop != nil, bundle.config.desktopSetUp != true { showSetup() }
    }

    // MARK: - Desktop setup (first boot of a ready-made Linux machine)

    private func showSetup() {
        guard setupOverlay == nil else { return }
        progress.phase = "Starting \(bundle.displayName)…"
        progress.fraction = nil
        progress.note = "The first start installs the desktop. It can take 10 minutes or more."
        let overlay = NSHostingView(rootView: ProgressScreen(model: progress, name: bundle.displayName,
                                                             kind: bundle.config.kind, brand: DistroBrand.of(bundle.config)))
        overlay.frame = vmView.bounds
        overlay.autoresizingMask = [.width, .height]
        vmView.addSubview(overlay)
        setupOverlay = overlay
        // A sleeping Mac drops the guest's downloads.
        setupActivity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                              reason: "Installing a desktop in \(bundle.displayName)")
        // The guest repeats its step every second. If it goes quiet, show its console.
        lastSetupMessage = Date()
        setupWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { return }
                if self.state != .running { self.lastSetupMessage = Date() }   // paused
                if Date().timeIntervalSince(self.lastSetupMessage) > 180 {
                    Log.info("\(self.bundle.displayName): no word from the desktop setup; showing the console")
                    self.hideSetup()
                    return
                }
            }
        }
    }

    private func hideSetup() {
        setupWatchdog?.cancel()
        setupOverlay?.removeFromSuperview()
        setupOverlay = nil
        if let setupActivity { ProcessInfo.processInfo.endActivity(setupActivity) }
        setupActivity = nil
        progress.note = nil
        window.makeFirstResponder(vmView)
    }

    private func handleSetup(_ message: SetupMessage) {
        guard bundle.config.desktop != nil, bundle.config.desktopSetUp != true else { return }
        lastSetupMessage = Date()
        switch message {
        case .step(let text, let fraction):
            showSetup()
            progress.phase = text
            progress.fraction = fraction
        case .ready:
            Log.info("\(bundle.displayName): desktop installed")
            finishSetup()
            progress.phase = "Starting the desktop…"
            progress.fraction = nil
            // Keep the restart's boot messages covered until the login screen is due.
            setupWatchdog?.cancel()
            Task {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                hideSetup()
            }
        case .failed:
            Log.info("\(bundle.displayName): desktop setup failed")
            hideSetup()
            let name = bundle.config.desktop.flatMap(Desktop.init(rawValue:))?.name ?? "the desktop"
            let alert = NSAlert()
            alert.messageText = "Couldn’t install \(name)"
            alert.informativeText = "The machine works, with a text login, and tries again the next time it starts. "
                + "To see what went wrong, log in and read \(Desktop.logPath)."
            alert.beginSheetModal(for: window) { _ in }
        }
    }

    private func finishSetup() {
        bundle.config.desktopSetUp = true
        try? bundle.save()
    }

    private func showProgress(_ phase: String) {
        progress.phase = phase
        window.contentView = NSHostingView(rootView: ProgressScreen(model: progress, name: bundle.displayName,
                                                                    kind: bundle.config.kind,
                                                                    brand: DistroBrand.of(bundle.config)))
    }

    private func fail(_ error: Error) {
        state = .stopped
        let alert = NSAlert(error: error)
        alert.messageText = "“\(bundle.displayName)” couldn’t start"
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window) { _ in self.onFinished?(false) }
    }

    // MARK: - VZVirtualMachineDelegate

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        Task { @MainActor in
            self.state = .stopped
            if self.quitting || self.restarting || self.snapshotWork != nil { return }
            if self.finishInstallIfNeeded() { return }
            self.onFinished?(false)
        }
    }

    /// Virtualization has no warm reset: a guest "reboot" arrives as a stop.
    /// If that happens while the Linux installer is attached and the disk now
    /// holds a partition table, the install is done: eject the installer and
    /// boot from the disk, in the same window.
    private func finishInstallIfNeeded() -> Bool {
        guard bundle.config.kind == .linux, bootInstaller != nil, diskIsPartitioned() else { return false }
        bundle.config.installMedia = nil
        try? bundle.save()
        showProgress("Installation finished. Starting from the disk…")
        fitWindowToDisplay()
        Task {
            do {
                try await Task.sleep(nanoseconds: 600_000_000)
                try await makeVM(installer: bundle.config.installMedia, legacy: false).start()
                showScreen()
            } catch { fail(error) }
        }
        return true
    }

    /// Resizes the window to the guest display's shape (it changes when the
    /// Linux installer is attached or ejected).
    private func fitWindowToDisplay() {
        let size = VMSession.windowSize(bundle.config)
        if bundle.config.kind != .macOS { window.contentAspectRatio = size }
        let top = window.frame.maxY
        window.setContentSize(size)
        window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
    }

    // MARK: - Settings

    func applySettings(_ new: MachineConfig) {
        if let snapshotWork {   // it may be stopping or replacing the machine
            Task { await snapshotWork.value; applySettings(new) }
            return
        }
        let old = bundle.config
        bundle.config = new
        do { try bundle.save() } catch { NSAlert(error: error).beginSheetModal(for: window); return }
        // The network can change on a running machine: re-plug the card.
        if NetworkMode(old.network) != NetworkMode(new.network), let card = vm?.networkDevices.first {
            card.attachment = NetworkMode(new.network).attachment()
        }
        if old.installMedia != new.installMedia { syncInstaller() }
        if SettingsModel.needsRestart(old, new), let vm, vm.state == .running || vm.state == .paused {
            restart(vm)
        }
    }

    /// Shuts the guest down cleanly (forcing after 30 s) and boots it again
    /// with the current settings, in the same window.
    private func restart(_ vm: VZVirtualMachine) {
        restarting = true
        showProgress("Restarting with new settings…")
        Task {
            if vm.state == .paused { try? await vm.resume() }
            await shutDown(vm, timeout: 30)
            restarting = false
            fitWindowToDisplay()
            await boot()
        }
    }

    /// True when the disk has an MBR or GPT header, i.e. something installed onto it.
    private func diskIsPartitioned() -> Bool {
        guard let h = try? FileHandle(forReadingFrom: bundle.diskURL) else { return false }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 1024), d.count == 1024 else { return false }
        let gpt = d[512..<520].elementsEqual("EFI PART".utf8)
        let mbr = d[510] == 0x55 && d[511] == 0xAA
        return gpt || mbr
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        Task { @MainActor in self.fail(error) }
    }

    // MARK: - Window

    /// Closing the window doesn't stop the machine: it keeps running in the Dock.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window.orderOut(nil)
        return false
    }

    // MARK: - Controls

    func perform(_ action: RemoteAction) {
        Log.info("\(bundle.displayName): \(action.rawValue) requested from the command line")
        switch action {
        case .shutDown:
            guard let vm, vm.canRequestStop else { return }
            try? vm.requestStop()
        case .forceStop:
            forceStop()
        case .suspend:
            RemoteAction.quitApp()   // quitting suspends (or shuts down where it can't)
        }
    }

    /// Pulls the plug. The framework reports only guest-initiated stops to its
    /// delegate, so end the session here as guestDidStop would.
    private func forceStop() {
        guard let vm, vm.canStop else { return }
        Task {
            try? await vm.stop()
            state = .stopped
            if !quitting && !restarting { onFinished?(false) }
        }
    }

    func prepareToQuit(_ done: @escaping () -> Void) {
        quitting = true
        if let snapshotWork {
            Task { await snapshotWork.value; prepareToQuit(done) }
            return
        }
        guard let vm, vm.state == .running || vm.state == .paused else { done(); return }
        state = .stopping
        Task {
            if await suspend(vm) { done(); return }
            await shutDown(vm, timeout: 20)
            done()
        }
    }

    /// Saves the machine's memory to the bundle so the next double-click resumes it.
    private func suspend(_ vm: VZVirtualMachine) async -> Bool {
        #if !arch(arm64)
        return false   // Intel Macs can't save VM state: quitting shuts down instead
        #else
        guard let vmConfig else { return false }
        do { try vmConfig.validateSaveRestoreSupport() } catch {
            Log.info("\(bundle.displayName): can't suspend: \(error)"); return false
        }
        do {
            // The framework can't restore a drive on the USB controller.
            if !legacyLayout { await detachInstaller() }
            if vm.state == .running { try await vm.pause() }
            try await vm.saveMachineStateTo(url: bundle.stateURL)
            Log.info("\(bundle.displayName): suspended (installer at boot: \(bootInstaller ?? "none"))")
            if !legacyLayout {
                try JSONEncoder().encode(SavedBoot(installer: bootInstaller, dropped: sharesDropped)).write(to: savedBootURL)
            }
            try await vm.stop()
            return true
        } catch {
            Log.info("suspend failed: \(error)")
            try? FileManager.default.removeItem(at: bundle.stateURL)
            if vm.state == .paused { try? await vm.resume() }
            return false
        }
        #endif
    }

    // MARK: - Snapshots

    /// Whether this Mac can save the machine's memory. If not, it's shut down for a
    /// snapshot, so the disk is in good order, and started again.
    private var canSaveMemory: Bool {
        #if arch(arm64)
        return vmConfig.map { (try? $0.validateSaveRestoreSupport()) != nil } ?? false
        #else
        return false
        #endif
    }

    private func snapshotMenu(enabled: Bool) -> NSMenuItem {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem(title: "Take Snapshot…", enabled: enabled) { [weak self] in self?.askToTakeSnapshot() })
        let all = snapshots.all()
        if !all.isEmpty { menu.addItem(.separator()) }
        for s in all.reversed() {
            let actions = NSMenu()
            actions.autoenablesItems = false
            actions.addItem(NSMenuItem(title: "Go Back to This Snapshot…", enabled: enabled) { [weak self] in self?.askToGoBack(to: s) })
            actions.addItem(NSMenuItem(title: "Delete…", enabled: enabled) { [weak self] in self?.askToDelete(s) })
            let item = NSMenuItem(title: "\(s.name) (\(s.date.formatted(date: .abbreviated, time: .shortened)))", action: nil, keyEquivalent: "")
            item.submenu = actions
            menu.addItem(item)
        }
        let item = NSMenuItem(title: "Snapshots", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func askToTakeSnapshot() {
        let alert = NSAlert()
        alert.messageText = "Take a snapshot of “\(bundle.displayName)”?"
        alert.informativeText = canSaveMemory
            ? "You can go back to this moment later, with the same programs open. The machine pauses for a few seconds."
            : "You can go back to this moment later. The machine shuts down for the snapshot and starts again."
        let field = NSTextField(string: "Snapshot \(snapshots.all().count + 1)")
        field.frame = NSRect(x: 0, y: 0, width: 230, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Take Snapshot")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            self?.takeSnapshot(named: name.isEmpty ? "Snapshot" : name)
        }
    }

    private func askToGoBack(to s: Snapshot) {
        let alert = NSAlert()
        alert.messageText = "Go back to “\(s.name)”?"
        alert.informativeText = "“\(bundle.displayName)” returns to how it was on \(s.date.formatted(date: .long, time: .shortened)). "
            + "Everything changed since then is lost, unless you save it as a snapshot first."
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Take a snapshot of the machine as it is now"
        alert.suppressionButton?.state = .on
        alert.addButton(withTitle: "Go Back")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            self?.goBack(to: s, savingCurrent: alert.suppressionButton?.state == .on)
        }
    }

    private func askToDelete(_ s: Snapshot) {
        let alert = NSAlert()
        alert.messageText = "Delete the snapshot “\(s.name)”?"
        alert.informativeText = "The machine itself doesn’t change, but you can’t go back to this moment anymore."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            do { try self.snapshots.delete(s.id) } catch { NSAlert(error: error).beginSheetModal(for: self.window) }
        }
    }

    /// For `terrarium snapshot`: errors go to `done` rather than on screen.
    func perform(_ r: SnapshotRequest, done: @escaping (Error?) -> Void) {
        if let problem = bundle.snapshotProblem { done(VMError(problem)); return }
        switch r.action {
        case .take: takeSnapshot(named: r.name ?? "Snapshot", done: done)
        case .goBack:
            guard let s = snapshots.all().first(where: { $0.id == r.snapshot }) else { done(VMError("That snapshot is gone.")); return }
            goBack(to: s, savingCurrent: r.savingCurrent, done: done)
        }
    }

    func takeSnapshot(named name: String, done: ((Error?) -> Void)? = nil) {
        snapshotWorking("Taking snapshot…", done: done) {
            try await self.saveSnapshot(named: name)
            if self.vm?.state == .stopped { await self.boot() }
        }
    }

    func goBack(to s: Snapshot, savingCurrent: Bool, done: ((Error?) -> Void)? = nil) {
        snapshotWorking("Going back…", done: done) {
            if savingCurrent { try await self.saveSnapshot(named: "Before going back to \(s.name)", resume: false) }
            self.restarting = true
            defer { self.restarting = false }
            self.showProgress("Going back to “\(s.name)”…")
            if let vm = self.vm, vm.state != .stopped { try await vm.stop() }
            let store = self.snapshots, current = self.bundle.config
            var failure: Error?
            do {
                self.bundle.config = try await Task.detached { try store.restore(s, current: current) }.value
                Log.info("\(self.bundle.displayName): went back to snapshot \(s.name)")
            } catch {
                // Nothing was replaced, or boot() completes it: start whatever is there.
                failure = error
            }
            self.fitWindowToDisplay()
            await self.boot()
            if let failure { throw failure }
        }
    }

    private func snapshotWorking(_ title: String, done: ((Error?) -> Void)?, _ work: @escaping @MainActor () async throws -> Void) {
        guard !quitting, !restarting, snapshotWork == nil, let vm, vm.state == .running || vm.state == .paused else {
            done?(VMError("\(bundle.displayName) is busy. Try again in a moment."))
            return
        }
        window.subtitle = title
        snapshotWork = Task {
            var failure: Error?
            do { try await work() } catch {
                Log.info("\(bundle.displayName): snapshot failed: \(error)")
                if done == nil { NSAlert(error: error).beginSheetModal(for: window) { _ in } }
                failure = error
            }
            snapshotWork = nil
            window.subtitle = self.vm?.state == .paused ? "Paused" : ""
            if failure == nil, self.vm?.state != .running, self.vm?.state != .paused {
                failure = VMError("\(bundle.displayName) didn’t start again. See its window.")
            }
            done?(failure)
        }
    }

    /// Saves the machine as it is. Afterwards it runs on, unless `resume` is false or
    /// its memory can't be saved: then it's left paused or shut down.
    private func saveSnapshot(named name: String, resume: Bool = true) async throws {
        guard let vm else { return }
        let live = canSaveMemory, store = snapshots, config = bundle.config, snapshot = Snapshot(name: name)
        let free = (try? bundle.url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let need = Int64(live ? config.memoryMiB : 0) * 1_048_576 + 1_073_741_824
        if let free, free < need {
            throw VMError("There isn’t enough free space for a snapshot. It can take up to \(need / 1_073_741_824) GB, "
                          + "and this Mac has \(max(0, free) / 1_073_741_824) GB free.")
        }
        let wasRunning = vm.state == .running
        do {
            try store.begin(snapshot)
            #if arch(arm64)
            if live {
                // As for suspending: the framework can't restore a drive on the USB controller.
                if !legacyLayout { await detachInstaller() }
                if wasRunning { try await vm.pause() }
                let dir = store.folder(of: snapshot.id)
                try await vm.saveMachineStateTo(url: dir.appendingPathComponent("state.vzsave"))
                if !legacyLayout {
                    try JSONEncoder().encode(SavedBoot(installer: bootInstaller, dropped: sharesDropped))
                        .write(to: dir.appendingPathComponent("state.json"))
                }
            }
            #endif
            if !live {
                restarting = true
                defer { restarting = false }
                showProgress("Shutting down for the snapshot…")
                if vm.state == .paused { try await vm.resume() }
                await shutDown(vm, timeout: 60)
            }
            try await Task.detached { try store.finish(snapshot, config: config) }.value
            Log.info("\(bundle.displayName): snapshot \(name) taken (\(live ? "with memory" : "disk only"))")
        } catch {
            try? store.delete(snapshot.id)
            if vm.state == .paused, wasRunning { try? await vm.resume() }
            if vm.state == .stopped { await boot() } else { syncInstaller() }
            throw error
        }
        if live, resume {
            if wasRunning { try await vm.resume() }
            syncInstaller()
        }
    }

    private func shutDown(_ vm: VZVirtualMachine, timeout: TimeInterval) async {
        if vm.canRequestStop { try? vm.requestStop() }
        let deadline = Date().addingTimeInterval(timeout)
        while vm.state != .stopped && vm.state != .error && Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if vm.state != .stopped, vm.canStop { try? await vm.stop() }
    }

    func machineMenuItems() -> [NSMenuItem] {
        let busy = snapshotWork != nil
        let running = vm?.state == .running && !busy
        let paused = vm?.state == .paused && !busy
        var items: [NSMenuItem] = [
            NSMenuItem(title: paused ? "Resume" : "Pause", key: "p", modifiers: [.command, .option],
                       enabled: running || paused) { [weak self] in
                guard let vm = self?.vm else { return }
                Task { if vm.state == .paused { try? await vm.resume() } else { try? await vm.pause() } }
            },
            NSMenuItem(title: "Suspend and Quit", key: "q", modifiers: [.command, .option],
                       enabled: running || paused) { NSApp.terminate(nil) },
            NSMenuItem(title: "Shut Down", key: "", enabled: running) { [weak self] in
                try? self?.vm?.requestStop()
            },
            NSMenuItem(title: "Force Stop", key: "", enabled: running || paused) { [weak self] in
                self?.forceStop()
            },
            .separator(),
            NSMenuItem(title: typing == nil ? "Paste as Keystrokes" : "Stop Typing", key: "v", modifiers: [.command, .option],
                       enabled: running && (typing != nil || (NSPasteboard.general.string(forType: .string) != nil && KeyTyper.isAvailable(for: vm)))) { [weak self] in
                guard let self else { return }
                if let t = self.typing { t.cancel(); self.typing = nil } else { self.pasteAsKeystrokes() }
            },
            // Not while the first start installs a desktop: its progress can't be picked up again.
            snapshotMenu(enabled: (running || paused) && setupOverlay == nil),
            .separator(),
        ]
        if bundle.config.kind == .linux {
            if bundle.config.installMedia != nil {
                items.append(NSMenuItem(title: "Eject Disc", key: "e") { [weak self] in self?.setInstaller(nil) })
            } else {
                items.append(NSMenuItem(title: "Insert Disc…") { [weak self] in self?.chooseInstaller() })
            }
        }
        items.append(NSMenuItem(title: "Show Dropped Files", enabled: FileManager.default.fileExists(atPath: bundle.droppedURL.path)) { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.activateFileViewerSelecting([self.bundle.droppedURL])
        })
        if NetworkMode(bundle.config.network) == .shared {
            let ip = Networking.ipAddress(forMAC: bundle.config.macAddress)
            if bundle.config.cloudImage != nil {
                let hasKey = !TerminalLogin.keyFiles().isEmpty   // password logins are off over SSH
                items.append(NSMenuItem(title: hasKey ? "Open in Terminal" : "Open in Terminal (Needs an SSH Key)",
                                        key: "t", modifiers: [.command, .option], enabled: running && ip != nil && hasKey) { [weak self] in
                    guard let self, let ip else { return }
                    do { try TerminalLogin.open(self.bundle, ip: ip) } catch { NSAlert(error: error).runModal() }
                })
            }
            items.append(NSMenuItem(title: ip.map { "Copy IP Address (\($0))" } ?? "IP Address Not Assigned Yet",
                                    enabled: ip != nil) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ip ?? "", forType: .string)
            })
        }
        return items
    }

    // MARK: - Dropped files

    private func sharedDirectories(_ folders: [String], dropped: Bool) -> [String: VZSharedDirectory] {
        var dirs: [String: VZSharedDirectory] = [:]
        for f in folders {
            let url = URL(fileURLWithPath: f)
            dirs[url.lastPathComponent] = VZSharedDirectory(url: url, readOnly: false)
        }
        if dropped {
            try? FileManager.default.createDirectory(at: bundle.droppedURL, withIntermediateDirectories: true)
            dirs["dropped"] = VZSharedDirectory(url: bundle.droppedURL, readOnly: false)
        }
        return dirs
    }

    /// Where the guest finds dropped files.
    private var droppedGuestPath: String {
        switch bundle.config.kind {
        case .macOS: return "/Volumes/My Shared Files/dropped"
        default: return bundle.config.cloudImage != nil ? "/mnt/terrarium/dropped" : "the “terrarium” share’s dropped folder"
        }
    }

    /// Copies files dragged onto the window into the shared "dropped" folder.
    func receiveDrop(_ urls: [URL]) {
        guard let vm, vm.state == .running || vm.state == .paused else { return }
        if !sharesDropped {
            // Resumed from an older suspension: add the folder to the live share if there is one.
            let tag = bundle.config.kind == .macOS ? VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag : "terrarium"
            guard let device = vm.directorySharingDevices.compactMap({ $0 as? VZVirtioFileSystemDevice }).first(where: { $0.tag == tag })
            else {
                let alert = NSAlert()
                alert.messageText = "Restart “\(bundle.displayName)” to drop files into it"
                alert.informativeText = "It was suspended by an earlier version of Terrarium, before it had a folder for dropped files."
                alert.beginSheetModal(for: window)
                return
            }
            let folders = (bundle.config.sharedFolders ?? []).filter { FileManager.default.fileExists(atPath: $0) }
            device.share = VZMultipleDirectoryShare(directories: sharedDirectories(folders, dropped: true))
            sharesDropped = true
        }
        let dest = bundle.droppedURL
        let name = bundle.displayName, guestPath = droppedGuestPath
        window.subtitle = "Copying \(urls.count) item\(urls.count == 1 ? "" : "s")…"
        Task { @MainActor [weak self] in
            // Copy off the main thread; only paths cross over.
            let (copied, failed) = await Task.detached(priority: .userInitiated) { () -> ([String], [String]) in
                let fm = FileManager.default
                try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
                var copied: [String] = [], failed: [String] = []
                for url in urls {
                    let target = VMSession.unusedURL(for: url.lastPathComponent, in: dest)
                    do { try fm.copyItem(at: url, to: target); copied.append(target.lastPathComponent) }
                    catch { failed.append("\(url.lastPathComponent): \(error.localizedDescription)") }
                }
                return (copied, failed)
            }.value
            guard let self else { return }
            Log.info("\(name): dropped \(copied.joined(separator: ", "))")
            let what = copied.count == 1 ? "“\(copied[0])”" : "\(copied.count) items"
            self.window.subtitle = copied.isEmpty ? "" : "Copied \(what) to \(guestPath)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                if self?.window.subtitle.hasPrefix("Copied") == true { self?.window.subtitle = "" }
            }
            if !failed.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Some items couldn’t be copied"
                alert.informativeText = failed.joined(separator: "\n")
                alert.beginSheetModal(for: self.window) { _ in }
            }
        }
    }

    /// "name.ext", or "name 2.ext", "name 3.ext"… if taken.
    nonisolated static func unusedURL(for name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    // MARK: - Paste as Keystrokes

    private var typing: Task<Void, Never>?

    /// Types the clipboard's text into the guest: for consoles, installers and
    /// macOS guests, where the clipboard isn't shared.
    private func pasteAsKeystrokes() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let (strokes, skipped) = KeyTyper.strokes(for: text)
        if skipped > 0 || strokes.count > 2000 {
            let alert = NSAlert()
            alert.messageText = "Type \(strokes.count) characters into “\(bundle.displayName)”?"
            var info: [String] = []
            if skipped > 0 {
                info.append("\(skipped) character\(skipped == 1 ? "" : "s") can’t be typed on a US keyboard and will be left out.")
            }
            if strokes.count > 2000 {
                let seconds = Int(Double(strokes.count) * 0.012) + 1
                info.append("Typing takes about \(seconds) seconds. Choose Machine ▸ Stop Typing to stop early.")
            }
            alert.informativeText = info.joined(separator: " ")
            alert.addButton(withTitle: "Type")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard !strokes.isEmpty else { return }
        typing = Task { @MainActor [weak self] in
            guard let view = self?.vmView else { return }
            await KeyTyper.type(strokes, into: view) { Task.isCancelled }
            self?.typing = nil
        }
    }

    func snapshot() -> CGImage? {
        guard window.contentView === vmView else { return nil }
        return grabber.latestFrame
    }

    // MARK: - Configuration

    private func buildConfiguration(installer: String?, attachInstaller: Bool, legacy: Bool) throws -> VZVirtualMachineConfiguration {
        let c = bundle.config
        let config = VZVirtualMachineConfiguration()
        config.cpuCount = max(VZVirtualMachineConfiguration.minimumAllowedCPUCount,
                              min(c.cpus, VZVirtualMachineConfiguration.maximumAllowedCPUCount))
        config.memorySize = max(VZVirtualMachineConfiguration.minimumAllowedMemorySize,
                                min(c.memoryMiB * 1024 * 1024, VZVirtualMachineConfiguration.maximumAllowedMemorySize))

        // Always .cached: with .automatic, Linux guests under load read back wrong
        // data from the disk (utmapp/UTM#4840), which corrupts their file system
        // and crashes programs and the kernel.
        var storage: [VZStorageDeviceConfiguration] = [
            VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
                url: bundle.diskURL, readOnly: false, cachingMode: .cached, synchronizationMode: .fsync)),
        ]
        if bundle.exists("seed.iso") {
            // Ready-made Linux: cloud-init's settings disc. Always attached, so
            // cloud-init keeps seeing the same machine and doesn't redo setup.
            storage.append(VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
                url: bundle.file("seed.iso"), readOnly: true)))
        }
        let (w, h) = VMSession.displaySize(c, installer: installer)

        switch c.kind {
        case .linux:
            let platform = VZGenericPlatformConfiguration()
            platform.machineIdentifier = try loadOrCreate("machine.id",
                load: { VZGenericMachineIdentifier(dataRepresentation: $0) },
                create: { VZGenericMachineIdentifier() }, data: { $0.dataRepresentation })
            if c.nestedVirtualization == true {
                guard #available(macOS 15, *), VZGenericPlatformConfiguration.isNestedVirtualizationSupported else {
                    throw VMError("Nested virtualization needs a Mac with an M3 chip or later and macOS 15 or later. "
                                  + "Turn it off in Settings ▸ General.")
                }
                platform.isNestedVirtualizationEnabled = true
            }
            config.platform = platform
            let boot = VZEFIBootLoader()
            let vars = bundle.file("efi.vars")
            boot.variableStore = bundle.exists("efi.vars")
                ? VZEFIVariableStore(url: vars)
                : try VZEFIVariableStore(creatingVariableStoreAt: vars)
            config.bootLoader = boot
            let isoDrive = try (attachInstaller ? installer : nil).map {
                VZUSBMassStorageDeviceConfiguration(attachment:
                    try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: $0), readOnly: true))
            }
            if #available(macOS 15, *), !legacy {
                // The installer sits on a USB controller so it can be ejected
                // and attached while the machine runs.
                let usb = VZXHCIControllerConfiguration()
                usb.usbDevices = isoDrive.map { [$0] } ?? []
                config.usbControllers = [usb]
            } else if let isoDrive {
                storage.append(isoDrive)
            }
            let gpu = VZVirtioGraphicsDeviceConfiguration()
            gpu.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: w, heightInPixels: h)]
            config.graphicsDevices = [gpu]
            config.keyboards = [VZUSBKeyboardConfiguration()]
            config.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]

            // Clipboard sharing via the SPICE agent (spice-vdagent in the guest).
            let console = VZVirtioConsoleDeviceConfiguration()
            let port = VZVirtioConsolePortConfiguration()
            port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
            let spice = VZSpiceAgentPortAttachment()
            spice.sharesClipboard = true
            port.attachment = spice
            console.ports[0] = port
            config.consoleDevices = [console]
            if c.desktop != nil {
                // Always there for these machines, so a suspended one still matches.
                let pipe = Pipe()
                pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                    let data = h.availableData
                    guard !data.isEmpty else { h.readabilityHandler = nil; return }
                    let messages = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { SetupMessage(line: String($0)) }
                    Task { @MainActor in messages.forEach { self?.handleSetup($0) } }
                }
                setupPipe = pipe
                let setup = VZVirtioConsolePortConfiguration()
                setup.name = Desktop.portName
                setup.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil,
                                                                    fileHandleForWriting: pipe.fileHandleForWriting)
                let device = VZVirtioConsoleDeviceConfiguration()
                device.ports[0] = setup
                config.consoleDevices.append(device)
            }

        case .macOS:
            #if arch(arm64)
            let platform = VZMacPlatformConfiguration()
            guard let model = VZMacHardwareModel(dataRepresentation: try Data(contentsOf: bundle.file("hardware.model"))),
                  let mid = VZMacMachineIdentifier(dataRepresentation: try Data(contentsOf: bundle.file("machine.id")))
            else { throw VMError("This macOS machine's hardware identity is damaged.") }
            platform.hardwareModel = model
            platform.machineIdentifier = mid
            platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: bundle.file("aux.img"))
            config.platform = platform
            config.bootLoader = VZMacOSBootLoader()
            let gpu = VZMacGraphicsDeviceConfiguration()
            gpu.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: w, heightInPixels: h,
                                                               pixelsPerInch: c.displayPPI ?? 144)]
            config.graphicsDevices = [gpu]
            config.keyboards = [VZMacKeyboardConfiguration()]
            config.pointingDevices = [VZMacTrackpadConfiguration(), VZUSBScreenCoordinatePointingDeviceConfiguration()]
            #else
            throw VMError("macOS virtual machines need a Mac with Apple silicon.")
            #endif

        case .container:
            throw VMError("Containers don’t run as virtual machines.")
        }
        config.storageDevices = storage

        let net = VZVirtioNetworkDeviceConfiguration()
        net.attachment = NetworkMode(c.network).attachment()
        if let s = c.macAddress, let mac = VZMACAddress(string: s) {
            net.macAddress = mac
        } else {
            let mac = VZMACAddress.randomLocallyAdministered()
            bundle.config.macAddress = mac.string
            try? bundle.save()
            net.macAddress = mac
        }
        config.networkDevices = [net]

        let sound = VZVirtioSoundDeviceConfiguration()
        let out = VZVirtioSoundDeviceOutputStreamConfiguration()
        out.sink = VZHostAudioOutputStreamSink()
        sound.streams = [out]
        config.audioDevices = [sound]

        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        config.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        var shares: [VZDirectorySharingDeviceConfiguration] = []
        let folders = (c.sharedFolders ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        sharesDropped = !resumingWithoutDropped
        if !folders.isEmpty || sharesDropped {
            let tag = c.kind == .macOS ? VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag : "terrarium"
            let fs = VZVirtioFileSystemDeviceConfiguration(tag: tag)
            fs.share = VZMultipleDirectoryShare(directories: sharedDirectories(folders, dropped: sharesDropped))
            shares.append(fs)
        }
        #if arch(arm64)
        if c.kind == .linux, c.rosetta == true, VZLinuxRosettaDirectoryShare.availability == .installed {
            let fs = VZVirtioFileSystemDeviceConfiguration(tag: "rosetta")
            fs.share = try VZLinuxRosettaDirectoryShare()
            shares.append(fs)
        }
        #endif
        config.directorySharingDevices = shares

        try config.validate()
        return config
    }

    private func loadOrCreate<T>(_ name: String, load: (Data) -> T?, create: () -> T, data: (T) -> Data) throws -> T {
        if let d = try? Data(contentsOf: bundle.file(name)), let v = load(d) { return v }
        let v = create()
        try data(v).write(to: bundle.file(name))
        return v
    }

    // MARK: - Ready-made Linux (first boot)

    private func prepareCloudImage() async throws {
        guard let image = CloudImage.named(bundle.config.cloudImage) else {
            throw VMError("This machine was made from an image Terrarium no longer knows (\(bundle.config.cloudImage ?? "?")).")
        }
        state = .preparing
        var file = image.cachedFile
        if file == nil {
            showProgress("Finding \(image.name)…")
            let url = try await image.resolveURL()
            let expected = try await image.publishedDigest(for: url)
            let dest = CloudImage.cacheDirectory.appendingPathComponent(url.lastPathComponent)
            // Download beside the cache, and keep it only if it matches the checksum.
            let partial = CloudImage.cacheDirectory.appendingPathComponent(".\(url.lastPathComponent).download")
            defer { try? FileManager.default.removeItem(at: partial) }
            showProgress("Downloading \(image.name)…")
            try await Downloader(progress: progress).download(url, to: partial)
            progress.fraction = nil
            showProgress("Verifying the download…")
            let actual = try await Task.detached(priority: .userInitiated) {
                try CloudImage.digest(of: partial, like: expected)
            }.value
            guard actual == expected else {
                Log.info("\(url.lastPathComponent): checksum mismatch, expected \(expected), got \(actual)")
                throw VMError("The downloaded \(image.name) image doesn’t match the checksum its publisher lists, so it wasn’t used. "
                              + "A mirror may be mid-update: try again in a while.")
            }
            Log.info("\(url.lastPathComponent): checksum verified")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: partial, to: dest)
            file = dest
        }
        guard let file else { return }
        progress.fraction = nil
        showProgress("Preparing the disk…")
        let disk = bundle.diskURL
        let bytes = (bundle.config.diskGiB ?? 64) * 1024 * 1024 * 1024
        try await Task.detached(priority: .userInitiated) { try image.makeDisk(from: file, at: disk, sizeBytes: bytes) }.value
        bundle.config.installed = true
        try bundle.save()
        Log.info("\(bundle.displayName): disk prepared from \(file.lastPathComponent)")
        progress.phase = "Starting…"
    }

    // MARK: - macOS installation (first boot)

    private func installMacOS() async throws {
        #if arch(arm64)
        state = .preparing
        var ipsw: URL
        var downloaded = false
        if let local = bundle.config.installMedia {
            ipsw = URL(fileURLWithPath: local)
        } else {
            ipsw = bundle.file("restore.ipsw")
            if !FileManager.default.fileExists(atPath: ipsw.path) {
                showProgress("Finding the latest macOS…")
                let latest = try await VZMacOSRestoreImage.latestSupported
                showProgress("Downloading macOS \(latest.operatingSystemVersion.string)…")
                try await Downloader(progress: progress).download(latest.url, to: ipsw)
            }
            downloaded = true
        }

        showProgress("Preparing installer…")
        let image = try await VZMacOSRestoreImage.image(from: ipsw)
        guard let req = image.mostFeaturefulSupportedConfiguration, req.hardwareModel.isSupported else {
            throw VMError("This Mac can’t run macOS \(image.operatingSystemVersion.string) as a virtual machine.")
        }
        try req.hardwareModel.dataRepresentation.write(to: bundle.file("hardware.model"))
        try VZMacMachineIdentifier().dataRepresentation.write(to: bundle.file("machine.id"))
        _ = try VZMacAuxiliaryStorage(creatingStorageAt: bundle.file("aux.img"),
                                      hardwareModel: req.hardwareModel, options: [.allowOverwrite])
        bundle.config.cpus = max(bundle.config.cpus, req.minimumSupportedCPUCount)
        bundle.config.memoryMiB = max(bundle.config.memoryMiB, req.minimumSupportedMemorySize / 1024 / 1024)
        try bundle.save()

        let vm = try makeVM(installer: nil, legacy: false)
        let installer = VZMacOSInstaller(virtualMachine: vm, restoringFromImageAt: ipsw)
        showProgress("Installing macOS \(image.operatingSystemVersion.string)…")
        let obs = installer.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let f = p.fractionCompleted
            DispatchQueue.main.async { self?.progress.fraction = f }
        }
        defer { obs.invalidate() }
        try await installer.install()

        bundle.config.installed = true
        try bundle.save()
        if downloaded { try? FileManager.default.removeItem(at: ipsw) }
        progress.fraction = nil
        progress.phase = "Starting…"
        #else
        throw VMError("macOS virtual machines need a Mac with Apple silicon.")
        #endif
    }
}

struct VMError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

extension OperatingSystemVersion {
    var string: String { patchVersion == 0 ? "\(majorVersion).\(minorVersion)" : "\(majorVersion).\(minorVersion).\(patchVersion)" }
}

#if arch(arm64)
extension VZMacOSRestoreImage {
    static var latestSupported: VZMacOSRestoreImage {
        get async throws {
            try await withCheckedThrowingContinuation { c in
                VZMacOSRestoreImage.fetchLatestSupported { c.resume(with: $0) }
            }
        }
    }
    static func image(from url: URL) async throws -> VZMacOSRestoreImage {
        try await withCheckedThrowingContinuation { c in
            VZMacOSRestoreImage.load(from: url) { c.resume(with: $0) }
        }
    }
}
#endif

// MARK: - Progress UI (installs, downloads)

@MainActor
final class ProgressModel: ObservableObject {
    @Published var phase = ""
    @Published var fraction: Double?
    @Published var note: String?
}

struct ProgressScreen: View {
    @ObservedObject var model: ProgressModel
    let name: String
    let kind: MachineKind
    var brand: DistroBrand? = nil

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.13), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 18) {
                if let logo = brand?.logoImage {
                    // The distribution's logo, shown like the Apple logo for macOS.
                    Image(nsImage: logo)
                        .renderingMode(.template)
                        .resizable().scaledToFit()
                        .frame(width: 84, height: 84)
                        .foregroundStyle(.white.opacity(0.92))
                } else {
                    Image(systemName: kind == .macOS ? "apple.logo" : "terminal")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(.white.opacity(0.9))
                }
                Text(name).font(.title2.weight(.semibold)).foregroundStyle(.white)
                Text(model.phase).foregroundStyle(.white.opacity(0.7))
                if let f = model.fraction {
                    ProgressView(value: f).frame(width: 280).tint(.white)
                    Text("\(Int(f * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                } else {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                }
                if let note = model.note {
                    Text(note).font(.callout).foregroundStyle(.white.opacity(0.45)).padding(.top, 8)
                }
            }
        }
    }
}

/// Downloads with progress, moving the result into place when complete.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    private let progress: ProgressModel
    private var continuation: CheckedContinuation<Void, Error>?
    private var destination: URL!

    init(progress: ProgressModel) { self.progress = progress }

    func download(_ url: URL, to dest: URL) async throws {
        destination = dest
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            continuation = c
            session.downloadTask(with: url).resume()
        }
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let f = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in self.progress.fraction = f }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume()
        } catch { continuation?.resume(throwing: error) }
        continuation = nil
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation?.resume(throwing: error); continuation = nil }
    }
}
