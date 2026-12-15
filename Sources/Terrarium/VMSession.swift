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
    private let vmView = VZVirtualMachineView()
    private let progress = ProgressModel()
    private var stateObservation: NSKeyValueObservation?
    private var quitting = false
    private var restarting = false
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
        if c.kind == .linux {
            if let w = c.displayWidth, let h = c.displayHeight, linuxModes.contains(where: { $0 == (w, h) }) {
                return (w, h)
            }
            return c.installMedia != nil ? (1024, 768) : (1280, 800)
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
            // A Retina display matching the host screen's density.
            let d = screen.map { VZMacGraphicsDisplayConfiguration(for: $0, sizeInPoints: points) }
            bundle.config.displayWidth = d?.widthInPixels ?? Int(points.width * 2)
            bundle.config.displayHeight = d?.heightInPixels ?? Int(points.height * 2)
            bundle.config.displayPPI = d?.pixelsPerInch ?? 144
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

    private func boot() async {
        do {
            if bundle.config.kind == .macOS && bundle.config.installed != true {
                try await installMacOS()
            }
            try bundle.growDiskIfNeeded()
            let vm = try makeVM()
            if FileManager.default.fileExists(atPath: bundle.stateURL.path) {
                progress.phase = "Resuming…"
                do {
                    try await vm.restoreMachineStateFrom(url: bundle.stateURL)
                    try await vm.resume()
                    try? FileManager.default.removeItem(at: bundle.stateURL)
                    showScreen()
                    return
                } catch {
                    // Saved state no longer matches (config changed, OS update…): cold boot.
                    NSLog("Terrarium: restore failed, cold booting: \(error)")
                    try? FileManager.default.removeItem(at: bundle.stateURL)
                }
            }
            try await vm.start()
            showScreen()
        } catch {
            fail(error)
        }
    }

    private func makeVM() throws -> VZVirtualMachine {
        // Reuse a live VM; build a fresh one after an install or a stop.
        if let vm, vm.state != .stopped && vm.state != .error { return vm }
        let config = try buildConfiguration()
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
        window.subtitle = s == .paused ? "Paused" : ""
    }

    private func showScreen() {
        window.contentView = vmView
        window.makeFirstResponder(vmView)
        grabber.attach(to: window, view: vmView)
    }

    private func showProgress(_ phase: String) {
        progress.phase = phase
        window.contentView = NSHostingView(rootView: ProgressScreen(model: progress, name: bundle.displayName,
                                                                    kind: bundle.config.kind))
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
            if self.quitting || self.restarting { return }
            if self.finishInstallIfNeeded() { return }
            self.onFinished?(false)
        }
    }

    /// Virtualization has no warm reset: a guest "reboot" arrives as a stop.
    /// If that happens while the Linux installer is attached and the disk now
    /// holds a partition table, the install is done: eject the installer and
    /// boot from the disk, in the same window.
    private func finishInstallIfNeeded() -> Bool {
        guard bundle.config.kind == .linux, bundle.config.installMedia != nil, diskIsPartitioned() else { return false }
        bundle.config.installMedia = nil
        try? bundle.save()
        showProgress("Installation finished. Starting from the disk…")
        fitWindowToDisplay()
        Task {
            do {
                try await Task.sleep(nanoseconds: 600_000_000)
                try await makeVM().start()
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
        let old = bundle.config
        bundle.config = new
        do { try bundle.save() } catch { NSAlert(error: error).beginSheetModal(for: window); return }
        // The network can change on a running machine: re-plug the card.
        if NetworkMode(old.network) != NetworkMode(new.network), let card = vm?.networkDevices.first {
            card.attachment = NetworkMode(new.network).attachment()
        }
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

    func prepareToQuit(_ done: @escaping () -> Void) {
        quitting = true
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
        guard let vmConfig, (try? vmConfig.validateSaveRestoreSupport()) != nil else { return false }
        do {
            if vm.state == .running { try await vm.pause() }
            try await vm.saveMachineStateTo(url: bundle.stateURL)
            try await vm.stop()
            return true
        } catch {
            NSLog("Terrarium: suspend failed: \(error)")
            try? FileManager.default.removeItem(at: bundle.stateURL)
            if vm.state == .paused { try? await vm.resume() }
            return false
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
        let running = vm?.state == .running
        let paused = vm?.state == .paused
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
                guard let vm = self?.vm else { return }
                Task { try? await vm.stop() }
            },
            .separator(),
        ]
        if NetworkMode(bundle.config.network) == .shared {
            let ip = Networking.ipAddress(forMAC: bundle.config.macAddress)
            items.append(NSMenuItem(title: ip.map { "Copy IP Address (\($0))" } ?? "IP Address Not Assigned Yet",
                                    enabled: ip != nil) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ip ?? "", forType: .string)
            })
        }
        return items
    }

    func snapshot() -> CGImage? {
        guard window.contentView === vmView else { return nil }
        return grabber.latestFrame
    }

    // MARK: - Configuration

    private func buildConfiguration() throws -> VZVirtualMachineConfiguration {
        let c = bundle.config
        let config = VZVirtualMachineConfiguration()
        config.cpuCount = max(VZVirtualMachineConfiguration.minimumAllowedCPUCount,
                              min(c.cpus, VZVirtualMachineConfiguration.maximumAllowedCPUCount))
        config.memorySize = max(VZVirtualMachineConfiguration.minimumAllowedMemorySize,
                                min(c.memoryMiB * 1024 * 1024, VZVirtualMachineConfiguration.maximumAllowedMemorySize))

        var storage: [VZStorageDeviceConfiguration] = [
            VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
                url: bundle.diskURL, readOnly: false, cachingMode: .automatic, synchronizationMode: .fsync)),
        ]
        let (w, h) = VMSession.displaySize(c)

        switch c.kind {
        case .linux:
            let platform = VZGenericPlatformConfiguration()
            platform.machineIdentifier = try loadOrCreate("machine.id",
                load: { VZGenericMachineIdentifier(dataRepresentation: $0) },
                create: { VZGenericMachineIdentifier() }, data: { $0.dataRepresentation })
            config.platform = platform
            let boot = VZEFIBootLoader()
            let vars = bundle.file("efi.vars")
            boot.variableStore = bundle.exists("efi.vars")
                ? VZEFIVariableStore(url: vars)
                : try VZEFIVariableStore(creatingVariableStoreAt: vars)
            config.bootLoader = boot
            if let iso = c.installMedia {
                storage.append(VZUSBMassStorageDeviceConfiguration(attachment:
                    try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: iso), readOnly: true)))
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

        case .macOS:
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
        if !folders.isEmpty {
            var dirs: [String: VZSharedDirectory] = [:]
            for f in folders {
                let url = URL(fileURLWithPath: f)
                dirs[url.lastPathComponent] = VZSharedDirectory(url: url, readOnly: false)
            }
            let tag = c.kind == .macOS ? VZVirtioFileSystemDeviceConfiguration.macOSGuestAutomountTag : "terrarium"
            let fs = VZVirtioFileSystemDeviceConfiguration(tag: tag)
            fs.share = VZMultipleDirectoryShare(directories: dirs)
            shares.append(fs)
        }
        if c.kind == .linux, c.rosetta == true, VZLinuxRosettaDirectoryShare.availability == .installed {
            let fs = VZVirtioFileSystemDeviceConfiguration(tag: "rosetta")
            fs.share = try VZLinuxRosettaDirectoryShare()
            shares.append(fs)
        }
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

    // MARK: - macOS installation (first boot)

    private func installMacOS() async throws {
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

        let vm = try makeVM()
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

// MARK: - Progress UI (installs, downloads)

@MainActor
final class ProgressModel: ObservableObject {
    @Published var phase = ""
    @Published var fraction: Double?
}

struct ProgressScreen: View {
    @ObservedObject var model: ProgressModel
    let name: String
    let kind: MachineKind

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.13), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 18) {
                Image(systemName: kind == .macOS ? "apple.logo" : "terminal")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(.white.opacity(0.9))
                Text(name).font(.title2.weight(.semibold)).foregroundStyle(.white)
                Text(model.phase).foregroundStyle(.white.opacity(0.7))
                if let f = model.fraction {
                    ProgressView(value: f).frame(width: 280).tint(.white)
                    Text("\(Int(f * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                } else {
                    ProgressView().controlSize(.small).colorScheme(.dark)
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
