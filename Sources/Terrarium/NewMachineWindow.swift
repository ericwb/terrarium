import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The only window Terrarium shows that isn't a machine: it makes a machine file,
/// saves it wherever you like, and boots it.
@MainActor
final class NewMachineWindowController: NSWindowController, NSWindowDelegate {
    private let onCreated: (URL) -> Void
    private let onCancel: () -> Void
    private let model = NewMachineModel()

    init(onCreated: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        self.onCreated = onCreated
        self.onCancel = onCancel
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "New Machine"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let model = self.model
        window.contentView = NSHostingView(rootView: NewMachineView(model: model,
            create: { [weak self] in self?.create(model) },
            cancel: { [weak self] in self?.close() }))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Start from an installer the user opened in Finder (.iso or .ipsw).
    func prefill(installer url: URL) {
        model.prefill(installer: url)
        window?.title = "New Virtual Machine"
    }

    func windowWillClose(_ notification: Notification) { onCancel() }

    private func create(_ m: NewMachineModel) {
        guard let window else { return }
        let ext = m.kind == .container ? TerrariumType.containerExtension : TerrariumType.vmExtension
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(m.name).\(ext)"
        panel.allowedContentTypes = [m.kind == .container ? TerrariumType.container : TerrariumType.vm]
        panel.canCreateDirectories = true
        let machines = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Machines")
        try? FileManager.default.createDirectory(at: machines, withIntermediateDirectories: true)
        panel.directoryURL = machines
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let url = panel.url, let self else { return }
            do {
                try MachineBundle.create(at: url, config: m.config())
                // Give the new file a placeholder icon until it has a screen to show.
                let icon = PreviewTileView.render(image: nil, kind: m.config().kind, state: nil, size: 512)
                NSWorkspace.shared.setIcon(icon, forFile: url.path, options: [])
                self.window?.delegate = nil
                self.close()
                self.onCreated(url)
            } catch {
                NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }
}

@MainActor
final class NewMachineModel: ObservableObject {
    @Published var kind: MachineKind = .linux {
        didSet {
            installMedia = nil
            if name.isEmpty || defaultNames.contains(name) { name = defaultName }
        }
    }
    @Published var name = "Linux"
    @Published var cpus = min(4, ProcessInfo.processInfo.activeProcessorCount)
    @Published var memoryGiB = 4
    @Published var diskGiB = 64
    @Published var installMedia: URL?
    @Published var image = "ubuntu:latest"
    @Published var command = ""
    @Published var ports = ""
    @Published var shareHome = false
    /// Set when the wizard was opened from an installer file in Finder.
    @Published var fromInstaller = false

    func prefill(installer url: URL) {
        let isMac = url.pathExtension.lowercased() == "ipsw"
        kind = isMac ? .macOS : .linux
        installMedia = url          // after `kind`, whose didSet clears it
        fromInstaller = true
        name = isMac ? Self.macName(url) : Self.linuxName(url)
        if isMac { memoryGiB = max(memoryGiB, 8); diskGiB = max(diskGiB, 80) }
    }

    /// "ubuntu-24.04.1-live-server-arm64.iso" → "Ubuntu 24.04.1 Server"
    static func linuxName(_ url: URL) -> String {
        let noise: Set<String> = ["aarch64", "arm64", "arm", "amd64", "x86", "64", "x86_64", "x64", "i386", "i686",
                                  "live", "dvd", "dvd1", "netinst", "install", "installer", "iso", "boot", "efi"]
        let words = url.deletingPathExtension().lastPathComponent
            .split(whereSeparator: { "-_ ".contains($0) })
            .map(String.init)
            .filter { !noise.contains($0.lowercased()) }
        let name = words.map { w in w.prefix(1).uppercased() + w.dropFirst() }.joined(separator: " ")
        return name.isEmpty ? "Linux" : name
    }

    /// "UniversalMac_15.2_24C101_Restore.ipsw" → "macOS 15.2"
    static func macName(_ url: URL) -> String {
        let n = url.lastPathComponent
        if let r = n.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression) { return "macOS \(n[r])" }
        return "macOS"
    }

    /// VMs run the host's architecture: ARM64 on Apple silicon, x86_64 on Intel.
    var architectureWarning: String? {
        guard kind == .linux, let n = installMedia?.lastPathComponent.lowercased() else { return nil }
        if Host.isAppleSilicon {
            let intel = ["x86_64", "amd64", "x64", "i386", "i686"].contains { n.contains($0) }
            return intel ? "This looks like an Intel (x86_64) installer. This Mac runs ARM64 systems — look for an “arm64” or “aarch64” download." : nil
        } else {
            let arm = ["aarch64", "arm64"].contains { n.contains($0) }
            return arm ? "This looks like an ARM64 installer. This Intel Mac runs x86_64 systems — look for an “amd64” or “x86_64” download." : nil
        }
    }

    private let defaultNames = ["Linux", "macOS", "Container", "ubuntu"]
    private var defaultName: String {
        switch kind {
        case .linux: return "Linux"
        case .macOS: return "macOS"
        case .container: return "Container"
        }
    }

    var canCreate: Bool {
        switch kind {
        case .linux: return installMedia != nil
        case .macOS: return true
        case .container: return !image.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    func config() -> MachineConfig {
        var c = MachineConfig(kind: kind, cpus: cpus, memoryMiB: UInt64(memoryGiB) * 1024)
        switch kind {
        case .linux, .macOS:
            c.diskGiB = UInt64(diskGiB)
            c.installMedia = installMedia?.path
            if shareHome { c.sharedFolders = [NSHomeDirectory()] }
        case .container:
            c.image = image.trimmingCharacters(in: .whitespaces)
            let cmd = command.split(separator: " ").map(String.init)
            c.command = cmd.isEmpty ? nil : cmd
            let p = ports.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            c.ports = p.isEmpty ? nil : p
            if shareHome { c.volumes = ["\(NSHomeDirectory()):/host"] }
        }
        return c
    }
}

struct NewMachineView: View {
    @ObservedObject var model: NewMachineModel
    let create: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.fromInstaller {
                HStack(spacing: 12) {
                    Image(systemName: model.kind == .macOS ? "apple.logo" : "opticaldiscdrive")
                        .font(.system(size: 30, weight: .light))
                        .frame(width: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Install \(model.kind == .macOS ? "macOS" : "Linux") in a new virtual machine")
                            .font(.headline)
                        Text(model.installMedia?.lastPathComponent ?? "")
                            .font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding([.horizontal, .top], 20)
            } else {
            Picker("", selection: $model.kind) {
                Label("Linux", systemImage: "terminal").tag(MachineKind.linux)
                if Host.isAppleSilicon {   // macOS guests and containers need Apple silicon
                    Label("macOS", systemImage: "apple.logo").tag(MachineKind.macOS)
                    Label("Container", systemImage: "shippingbox").tag(MachineKind.container)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding([.horizontal, .top], 20)
            }

            Form {
                TextField("Name", text: $model.name)
                switch model.kind {
                case .linux:
                    if let warning = model.architectureWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).font(.callout)
                    }
                    fileRow(label: "Disc image", placeholder: "Choose an \(Host.guestArchitecture) install .iso…", types: [UTType(filenameExtension: "iso") ?? .diskImage, .diskImage])
                    resources(disk: true)
                    Toggle("Share my home folder", isOn: $model.shareHome)
                case .macOS:
                    fileRow(label: "Restore image", placeholder: "Latest macOS (downloads ~15 GB)", types: [UTType(filenameExtension: "ipsw") ?? .data])
                    resources(disk: true)
                    Toggle("Share my home folder", isOn: $model.shareHome)
                case .container:
                    TextField("Image", text: $model.image, prompt: Text("ubuntu:latest"))
                    TextField("Command", text: $model.command, prompt: Text("Image default"))
                    TextField("Ports", text: $model.ports, prompt: Text("8080:80, 5432:5432"))
                    resources(disk: false)
                    Toggle("Mount my home folder at /host", isOn: $model.shareHome)
                }
            }
            .formStyle(.grouped)

            HStack {
                Text(hint).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(model.fromInstaller ? "Create & Start…" : "Create…", action: create).keyboardShortcut(.defaultAction).disabled(!model.canCreate)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
    }

    private var hint: String {
        switch model.kind {
        case .linux: return "The disc is ejected when the installer restarts."
        case .macOS: return "Installs on first launch."
        case .container: return "Pulled on first launch."
        }
    }

    @ViewBuilder private func resources(disk: Bool) -> some View {
        Stepper("CPUs: \(model.cpus)", value: $model.cpus, in: 1...ProcessInfo.processInfo.activeProcessorCount)
        Stepper("Memory: \(model.memoryGiB) GB", value: $model.memoryGiB,
                in: 1...max(2, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) - 2))
        if disk {
            Stepper("Disk: \(model.diskGiB) GB", value: $model.diskGiB, in: 8...2048, step: 8)
        }
    }

    private func fileRow(label: String, placeholder: String, types: [UTType]) -> some View {
        LabeledContent(label) {
            HStack {
                Text(model.installMedia?.lastPathComponent ?? placeholder)
                    .foregroundStyle(model.installMedia == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = types
                    if panel.runModal() == .OK { model.installMedia = panel.url }
                }
                if model.installMedia != nil {
                    Button { model.installMedia = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                }
            }
        }
    }
}
