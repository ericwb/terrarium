import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Virtualization

/// Per-machine settings, like Get Info. Opened from Machine ▸ Settings… while
/// a machine runs, by ⌥-double-clicking a machine in Finder, or from
/// File ▸ Machine Settings….
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let bundle: MachineBundle
    private weak var session: MachineSession?
    private let model: SettingsModel
    var onClose: (() -> Void)?

    init(bundle: MachineBundle, session: MachineSession?) {
        self.bundle = bundle
        self.session = session
        model = SettingsModel(config: bundle.config, running: session?.state == .running || session?.state == .paused,
                              diskBytes: (try? bundle.diskURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0,
                              driveGiB: SizeChoices.driveGiB(at: bundle.url))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 660),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "\(bundle.displayName) Settings"
        window.representedURL = bundle.url
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let host = NSHostingController(rootView: SettingsView(model: model,
            apply: { [weak self] in self?.apply() },
            cancel: { [weak self] in self?.close() }))
        host.sizingOptions = [.preferredContentSize]   // the window follows the selected tab's height
        window.contentViewController = host
        if let parent = session?.window, parent.isVisible {
            window.setFrameTopLeftPoint(NSPoint(x: parent.frame.midX - 240, y: parent.frame.maxY - 40))
        } else { window.fitContentAndCenter() }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Each tab has its own height.
    func windowDidResize(_ notification: Notification) { window?.keepOnScreen() }

    func windowWillClose(_ notification: Notification) { onClose?() }

    private func apply() {
        let new = model.result()
        let old = bundle.config
        // Changing a suspended machine's hardware means it can't resume.
        if session == nil, bundle.exists("state.vzsave"), SettingsModel.needsRestart(old, new) {
            let alert = NSAlert()
            alert.messageText = "“\(bundle.displayName)” is suspended"
            alert.informativeText = "These changes need a fresh start, so the suspended session will be discarded, like pulling the plug. Shut the machine down from inside first to avoid losing unsaved work."
            alert.addButton(withTitle: "Discard Session and Apply")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            alert.beginSheetModal(for: window!) { r in
                guard r == .alertFirstButtonReturn else { return }
                try? FileManager.default.removeItem(at: self.bundle.stateURL)
                self.commit(new)
            }
            return
        }
        commit(new)
    }

    private func commit(_ new: MachineConfig) {
        if let session {
            session.applySettings(new)
        } else {
            var c = new
            if c.kind == .container, SettingsModel.needsRestart(bundle.config, c) { c.needsRecreate = true }
            bundle.config = c
            do { try bundle.save() } catch { NSAlert(error: error).runModal(); return }
            QuickLookCard.write(for: bundle)
        }
        close()
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    let original: MachineConfig
    let running: Bool
    let minDiskGiB: Int
    let driveGiB: Int

    @Published var cpus: Int
    @Published var memoryGiB: Int
    @Published var diskGiB: Int
    @Published var network: NetworkMode
    @Published var sharedFolders: [String]
    @Published var rosetta: Bool
    @Published var nested: Bool
    @Published var installMedia: String?
    // Containers
    @Published var image: String
    @Published var command: String
    @Published var ports: String
    @Published var env: String
    @Published var volumes: String

    init(config c: MachineConfig, running: Bool, diskBytes: UInt64, driveGiB: Int = SizeChoices.driveGiB()) {
        self.driveGiB = driveGiB
        original = c
        self.running = running
        let gib = Int((diskBytes + (1 << 30) - 1) >> 30)
        minDiskGiB = max(gib, Int(c.diskGiB ?? 0))
        cpus = c.cpus
        memoryGiB = max(1, Int(c.memoryMiB / 1024))
        diskGiB = minDiskGiB
        network = NetworkMode(c.network)
        sharedFolders = c.sharedFolders ?? []
        rosetta = c.rosetta ?? false
        nested = c.nestedVirtualization ?? false
        installMedia = c.installMedia
        image = c.image ?? ""
        command = (c.command ?? []).joined(separator: " ")
        ports = (c.ports ?? []).joined(separator: ", ")
        env = (c.env ?? []).joined(separator: ", ")
        volumes = (c.volumes ?? []).joined(separator: ", ")
    }

    var isContainer: Bool { original.kind == .container }

    func result() -> MachineConfig {
        var c = original
        c.cpus = cpus
        // Keep exact MiB if the GB value wasn't touched.
        if memoryGiB != Int(original.memoryMiB / 1024) { c.memoryMiB = UInt64(memoryGiB) * 1024 }
        func list(_ s: String) -> [String]? {
            let v = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return v.isEmpty ? nil : v
        }
        if isContainer {
            c.image = image.trimmingCharacters(in: .whitespaces)
            let cmd = command.split(separator: " ").map(String.init)
            c.command = cmd.isEmpty ? nil : cmd
            c.ports = list(ports)
            c.env = list(env)
            c.volumes = list(volumes)
        } else {
            if diskGiB != minDiskGiB { c.diskGiB = UInt64(diskGiB) }
            c.network = network == .shared ? nil : network.raw
            c.sharedFolders = sharedFolders.isEmpty ? nil : sharedFolders
            c.rosetta = rosetta ? true : nil
            c.nestedVirtualization = nested ? true : nil
            c.installMedia = installMedia
        }
        return c
    }

    var hasChanges: Bool { result() != original }

    /// Changes that a running machine can't take live (everything but the network).
    static func needsRestart(_ a: MachineConfig, _ b: MachineConfig) -> Bool {
        var a = a, b = b
        a.network = nil; b.network = nil
        a.macAddress = nil; b.macAddress = nil
        if a.kind != .container { a.installMedia = nil; b.installMedia = nil }   // ejects/attaches live
        return a != b
    }

    var applyTitle: String {
        guard running, Self.needsRestart(original, result()) else { return "Apply" }
        return isContainer ? "Recreate and Restart" : "Restart to Apply"
    }

    var footnote: String? {
        let restart = Self.needsRestart(original, result())
        if isContainer && restart {
            return "Applying recreates the container from its image. Changes made inside it are lost; files in mounted volumes are kept."
        }
        if running && restart { return "The machine shuts down and starts again with the new settings." }
        let r = result()
        let liveChanges = (network != NetworkMode(original.network)) || (!isContainer && r.installMedia != original.installMedia)
        if running && liveChanges { return "This takes effect immediately." }
        return nil
    }
}

extension MachineConfig: Equatable {
    static func == (a: MachineConfig, b: MachineConfig) -> Bool {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return (try? e.encode(a)) == (try? e.encode(b))
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    let apply: () -> Void
    let cancel: () -> Void

    /// Reopens on the tab used last, like other Mac settings windows.
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                if model.isContainer {
                    page { containerGeneral }.tabItem { Label("General", systemImage: "gearshape") }.tag("general")
                    page { containerPorts }.tabItem { Label("Ports", systemImage: "point.3.connected.trianglepath.dotted") }.tag("ports")
                    page { containerEnvironment }.tabItem { Label("Environment", systemImage: "list.bullet.rectangle") }.tag("environment")
                } else {
                    page { general }.tabItem { Label("General", systemImage: "cpu") }.tag("general")
                    page { storage }.tabItem { Label("Storage", systemImage: "internaldrive") }.tag("storage")
                    page { network }.tabItem { Label("Network", systemImage: "network") }.tag("network")
                    page { sharing }.tabItem { Label("Sharing", systemImage: "folder") }.tag("sharing")
                }
            }
            .padding([.horizontal, .top], 12)

            HStack(alignment: .top) {
                if let note = model.footnote {
                    Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(model.applyTitle, action: apply).keyboardShortcut(.defaultAction).disabled(!model.hasChanges)
            }
            .padding(16)
        }
        .frame(width: 500)
    }

    /// One tab: a grouped form sized to its content, never scrolling.
    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form { content() }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: VM tabs

    @ViewBuilder private var general: some View {
        Section {
            cpuRow
            memoryRow
        }
        if model.original.kind == .linux {
            Section {
                Toggle("Nested virtualization", isOn: $model.nested)
                    .disabled(!Self.nestedSupported && !model.nested)
            } footer: {
                note(Self.nestedSupported
                     ? "Lets the guest run its own virtual machines (KVM, or a hypervisor such as ESXi)."
                     : "Needs a Mac with an M3 chip or later and macOS 15 or later.")
            }
        }
    }

    private static var nestedSupported: Bool {
        if #available(macOS 15, *) { return VZGenericPlatformConfiguration.isNestedVirtualizationSupported }
        return false
    }

    private var cpuRow: some View {
        SizePicker(title: "CPUs", value: $model.cpus, choices: SizeChoices.cpus(current: model.cpus)) { "\($0)" }
    }

    private var memoryRow: some View {
        SizePicker(title: "Memory", value: $model.memoryGiB, choices: SizeChoices.memoryGiB(current: model.memoryGiB))
    }

    @ViewBuilder private var storage: some View {
        Section("Disk") {
            let sizes = SizeChoices.diskGiB(current: model.diskGiB, from: model.minDiskGiB, drive: model.driveGiB)
            LabeledContent("Size") {
                HStack(spacing: 12) {
                    SizeSlider(title: "Size", value: $model.diskGiB, choices: sizes)
                        .frame(width: 180)
                    SizeField(title: "Size in GB", value: $model.diskGiB, range: model.minDiskGiB...max(model.minDiskGiB, model.driveGiB), choices: sizes)
                }
            }
            if model.diskGiB > model.minDiskGiB {
                note("The disk grows when the machine next starts. Then grow the partition inside the guest, e.g. with GNOME Disks or `growpart` and `resize2fs`.")
            } else {
                note("Disks can grow but not shrink.")
            }
        }
        if model.original.kind == .linux {
            Section("CD/DVD Drive") {
                LabeledContent("Disc") {
                    HStack {
                        Text(model.installMedia.map { ($0 as NSString).lastPathComponent } ?? "Empty")
                            .foregroundStyle(model.installMedia == nil ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        if model.installMedia != nil {
                            Button("Eject") { model.installMedia = nil }
                        } else {
                            Button("Insert Disc…") {
                                let p = NSOpenPanel()
                                p.allowedContentTypes = [UTType("public.iso-image")!]
                                p.message = "Choose a disc image (.iso) to insert."
                                if p.runModal() == .OK { model.installMedia = p.url?.path }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var network: some View {
        Section {
            Picker("Connection", selection: $model.network) {
                ForEach(Networking.choices.filter { if case .bridged = $0 { return Networking.canBridge }; return true },
                        id: \.self) { Text($0.label).tag($0) }
            }
            if let mac = model.original.macAddress {
                LabeledContent("MAC address") { Text(mac).textSelection(.enabled).monospaced() }
            }
            if model.network == .shared {
                LabeledContent("IP address") {
                    if let ip = Networking.ipAddress(forMAC: model.original.macAddress) {
                        HStack {
                            Text(ip).textSelection(.enabled).monospaced()
                            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(ip, forType: .string) }
                                label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless).help("Copy")
                        }
                    } else {
                        Text("Not assigned yet").foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            if !Networking.canBridge {
                note("Bridged networking (the machine appearing on your network as its own device) needs Apple’s restricted networking entitlement, which this build doesn’t have.")
            }
        }
    }

    @ViewBuilder private var sharing: some View {
        Section {
            if model.sharedFolders.isEmpty {
                Text("No shared folders").foregroundStyle(.secondary)
            }
            ForEach(model.sharedFolders, id: \.self) { f in
                HStack {
                    Image(systemName: "folder")
                    Text((f as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { model.sharedFolders.removeAll { $0 == f } } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless)
                }
            }
            Button("Add Folder…") {
                let p = NSOpenPanel()
                p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
                if p.runModal() == .OK {
                    for u in p.urls where !model.sharedFolders.contains(u.path) { model.sharedFolders.append(u.path) }
                }
            }
        } header: {
            Text("Shared Folders")
        } footer: {
            note(sharingNote)
        }
        #if arch(arm64)
        if model.original.kind == .linux {
            Section {
                Toggle("Rosetta for Intel Linux programs", isOn: $model.rosetta)
                    .disabled(VZLinuxRosettaDirectoryShare.availability != .installed)
            }
        }
        #endif
    }

    private var sharingNote: String {
        let c = model.original
        if c.kind == .macOS { return "Shared folders appear in /Volumes/My Shared Files." }
        if c.cloudImage != nil { return "Shared folders appear in /mnt/terrarium." }
        return "In the guest: sudo mount -t virtiofs terrarium /mnt"
    }

    // MARK: Container tabs

    @ViewBuilder private var containerGeneral: some View {
        Section {
            TextField("Image", text: $model.image, prompt: Text("ubuntu:latest")).boxedField("Image", width: 300)
            TextField("Command", text: $model.command, prompt: Text("Image default")).boxedField("Command", width: 300)
        }
        Section {
            cpuRow
            memoryRow
        }
    }

    @ViewBuilder private var containerPorts: some View {
        Section {
            TextField("Ports", text: $model.ports, prompt: Text("8080:80, 5432:5432")).boxedField("Ports", width: 300)
        } footer: {
            note("host:container pairs, separated by commas.")
        }
    }

    @ViewBuilder private var containerEnvironment: some View {
        Section {
            TextField("Variables", text: $model.env, prompt: Text("KEY=value, OTHER=value")).boxedField("Variables", width: 300)
            TextField("Volumes", text: $model.volumes, prompt: Text("/Users/me/src:/src")).boxedField("Volumes", width: 300)
        } footer: {
            note("Separate entries with commas. Volumes are host-path:container-path.")
        }
    }
}
