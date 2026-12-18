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
        let host = NSHostingController(rootView: NewMachineView(model: model,
            create: { [weak self] in self?.create(model) },
            cancel: { [weak self] in self?.close() }))
        host.sizingOptions = [.preferredContentSize]   // the window fits the form; no scrolling
        window.contentViewController = host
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
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(m.name).\(TerrariumType.fileExtension)"
        panel.allowedContentTypes = [TerrariumType.machine]
        panel.canCreateDirectories = true
        let machines = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Machines")
        try? FileManager.default.createDirectory(at: machines, withIntermediateDirectories: true)
        panel.directoryURL = machines
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let url = panel.url, let self else { return }
            Task { await self.create(m, at: url, in: window) }
        }
    }

    private func create(_ m: NewMachineModel, at url: URL, in window: NSWindow) async {
        do {
            let config = m.config()
            let hostname = CloudInit.hostname(for: url.deletingPathExtension().lastPathComponent)
            // A runner needs its registration token before the seed is written.
            var runner: GitHubRunner.Setup?
            if m.isRunner, let target = GitHubRunner.Target(m.runnerTarget) {
                m.preparing = true
                defer { m.preparing = false }
                runner = try await GitHubRunner.prepare(target: target, labels: GitHubRunner.labels(m.runnerLabels),
                                                        name: hostname, token: m.runnerToken)
            }
            let bundle = try MachineBundle.create(at: url, config: config)
            if config.cloudImage != nil {
                var seed = CloudInit(family: m.cloudImage.family, user: m.user, password: m.password,
                                     hostname: hostname, instanceID: config.id)
                seed.runner = runner
                try seed.writeSeed(to: bundle.file("seed.iso"))
            }
            // Give the new file a placeholder icon until it has a screen to show.
            let icon = PreviewTileView.render(image: nil, kind: config.kind, brand: DistroBrand.of(config), state: nil, size: 512)
            NSWorkspace.shared.setIcon(icon, forFile: url.path, options: [])
            QuickLookCard.write(for: bundle)
            self.window?.delegate = nil
            self.close()
            self.onCreated(url)
        } catch {
            NSAlert(error: error).beginSheetModal(for: window) { _ in }
        }
    }
}

@MainActor
final class NewMachineModel: ObservableObject {
    enum LinuxSource: Hashable { case ready, disc }

    @Published var kind: MachineKind = .linux {
        didSet {
            installMedia = nil
            refreshName()
        }
    }
    @Published var source: LinuxSource = .ready { didSet { refreshName() } }
    @Published var cloudImage: CloudImage = CloudImage.catalog[0] { didSet { refreshName() } }
    @Published var user = CloudInit.defaultUser()
    @Published var password = ""
    @Published var confirmPassword = ""
    @Published var name = ""
    @Published var cpus = min(4, ProcessInfo.processInfo.activeProcessorCount)
    @Published var memoryGiB = 4
    @Published var diskGiB = 64
    @Published var installMedia: URL?
    @Published var image = "ubuntu:latest" { didSet { refreshName() } }
    @Published var command = ""
    @Published var ports = ""
    @Published var shareHome = false
    // Ready-made GitHub Actions runner
    @Published var runnerTarget = ""
    @Published var runnerLabels = "terrarium"
    @Published var runnerToken = ""
    @Published var preparing = false   // getting the runner's registration token
    var isRunner: Bool { kind == .linux && source == .ready && cloudImage.role == .githubRunner }
    /// Set when the wizard was opened from an installer file in Finder.
    @Published var fromInstaller = false

    func prefill(installer url: URL) {
        let isMac = url.pathExtension.lowercased() == "ipsw"
        kind = isMac ? .macOS : .linux
        source = .disc
        installMedia = url          // after `kind`, whose didSet clears it
        fromInstaller = true
        suggestName(isMac ? Self.macName(url) : Self.linuxName(url))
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

    init() { refreshName() }

    /// Fills in a popular image, and its usual port mapping if none is set yet.
    func choose(_ p: PopularImage) {
        image = p.image
        if let ports = p.ports, self.ports.trimmingCharacters(in: .whitespaces).isEmpty { self.ports = ports }
    }

    /// The name the wizard last filled in. While the field still shows it, the
    /// name follows the kind, distribution and image; once you type your own,
    /// it's left alone.
    private var suggestedName = ""

    private var defaultName: String {
        switch kind {
        case .linux: return source == .ready ? cloudImage.shortName : "Linux"
        case .macOS: return "macOS"
        case .container: return Self.containerName(image)
        }
    }

    private func refreshName() {
        guard name.isEmpty || name == suggestedName else { return }
        suggestName(defaultName)
    }

    private func suggestName(_ base: String) {
        suggestedName = Self.unusedName(base, ext: TerrariumType.fileExtension)
        name = suggestedName
    }

    /// The image's name as written: "ubuntu:latest" → "ubuntu", "postgres:16" → "postgres 16",
    /// "ghcr.io/acme/web-api:2.1" → "web-api 2.1", "redis@sha256:…" → "redis".
    static func containerName(_ image: String) -> String {
        var ref = image.trimmingCharacters(in: .whitespaces)
        if let at = ref.firstIndex(of: "@") { ref = String(ref[..<at]) }   // digest
        var parts = ref.split(separator: "/").map(String.init)
        // A leading registry host ("ghcr.io", "localhost:5000") isn't part of the name.
        if parts.count > 1, let first = parts.first, first.contains(".") || first.contains(":") || first == "localhost" {
            parts.removeFirst()
        }
        guard var last = parts.last, !last.isEmpty else { return "Container" }
        var tag: String?
        if let colon = last.lastIndex(of: ":") {
            tag = String(last[last.index(after: colon)...])
            last = String(last[..<colon])
        }
        guard !last.isEmpty else { return "Container" }
        // Keep the image's own spelling; Finder names can't contain ":", so the tag follows a space.
        if let tag, !tag.isEmpty, tag != "latest" { return "\(last) \(tag)" }
        return last
    }

    /// `base`, or "base 2", "base 3"… if a machine by that name is already in ~/Machines.
    static func unusedName(_ base: String, ext: String) -> String {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Machines")
        func taken(_ n: String) -> Bool {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(n).\(ext)").path)
        }
        guard taken(base) else { return base }
        var i = 2
        while taken("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }

    var canCreate: Bool {
        switch kind {
        case .linux: return source == .ready ? accountProblem == nil && runnerProblem == nil && !preparing : installMedia != nil
        case .macOS: return true
        case .container: return !image.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// Why the ready-made account can't be created yet (nil when it can).
    var accountProblem: String? {
        if !CloudInit.isValidUser(user) { return "User names use lower-case letters, digits, - and _." }
        if password.isEmpty { return "Choose a password (used to log in and for sudo)." }
        if password != confirmPassword { return "The passwords don’t match." }
        return nil
    }

    /// Why the runner can't be set up yet (nil when it can, or isn't a runner).
    var runnerProblem: String? {
        guard isRunner else { return nil }
        if runnerTarget.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the repository (owner/repo) or organization to register with." }
        if GitHubRunner.Target(runnerTarget) == nil { return "Use owner/repo, an organization name, or a github.com URL." }
        return nil
    }

    func config() -> MachineConfig {
        var c = MachineConfig(kind: kind, cpus: cpus, memoryMiB: UInt64(memoryGiB) * 1024)
        switch kind {
        case .linux, .macOS:
            c.diskGiB = UInt64(diskGiB)
            if kind == .linux && source == .ready {
                c.cloudImage = cloudImage.id
                if isRunner { c.githubRunner = GitHubRunner.Target(runnerTarget)?.url }
            } else {
                c.installMedia = installMedia?.path
            }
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
                switch model.kind {
                case .linux:
                    Section {
                        TextField("Name", text: $model.name)
                        if !model.fromInstaller {
                            Picker("Start from", selection: $model.source) {
                                Text("Ready-made image").tag(NewMachineModel.LinuxSource.ready)
                                Text("Install from disc").tag(NewMachineModel.LinuxSource.disc)
                            }
                        }
                        if model.source == .ready {
                            Picker("Distribution", selection: $model.cloudImage) {
                                ForEach(CloudImage.sections, id: \.0) { section, images in
                                    Section(section) {
                                        ForEach(images) { Text($0.name).tag($0) }
                                    }
                                }
                            }
                        } else {
                            if let warning = model.architectureWarning {
                                Label(warning, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange).font(.callout)
                            }
                            fileRow(label: "Disc image", placeholder: "Choose an \(Host.guestArchitecture) install .iso…", types: [UTType(filenameExtension: "iso") ?? .diskImage, .diskImage])
                        }
                    }
                    if model.source == .ready {
                        Section("Account") {
                            TextField("User name", text: $model.user)
                            SecureField("Password", text: $model.password, prompt: Text("For login and sudo"))
                            SecureField("Confirm", text: $model.confirmPassword, prompt: Text("Type it again"))
                        }
                        if model.isRunner {
                            Section("GitHub") {
                                TextField("Register with", text: $model.runnerTarget, prompt: Text("owner/repo or organization"))
                                TextField("Labels", text: $model.runnerLabels, prompt: Text("terrarium"))
                                SecureField("Token", text: $model.runnerToken, prompt: Text("Optional: gets one with gh"))
                            }
                        }
                    }
                    Section("Resources") {
                        resources(disk: true)
                        Toggle("Share my home folder", isOn: $model.shareHome)
                    }
                case .macOS:
                    TextField("Name", text: $model.name)
                    fileRow(label: "Restore image", placeholder: "Latest macOS (downloads ~15 GB)", types: [UTType(filenameExtension: "ipsw") ?? .data])
                    resources(disk: true)
                    Toggle("Share my home folder", isOn: $model.shareHome)
                case .container:
                    TextField("Name", text: $model.name)
                    LabeledContent("Image") {
                        HStack {
                            TextField("Image", text: $model.image, prompt: Text("ubuntu:latest")).labelsHidden()
                            Menu("Popular") {
                                ForEach(PopularImage.groups, id: \.0) { group, images in
                                    Section(group) {
                                        ForEach(images) { p in
                                            Button("\(p.title)  —  \(p.image)") { model.choose(p) }
                                        }
                                    }
                                }
                            }
                            .menuStyle(.borderlessButton).fixedSize()
                        }
                    }
                    TextField("Command", text: $model.command, prompt: Text("Image default"))
                    TextField("Ports", text: $model.ports, prompt: Text("8080:80, 5432:5432"))
                    resources(disk: false)
                    Toggle("Mount my home folder at /host", isOn: $model.shareHome)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(model.fromInstaller || (model.kind == .linux && model.source == .ready) ? "Create & Start…" : "Create…", action: create).keyboardShortcut(.defaultAction).disabled(!model.canCreate)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
    }

    private var hint: String {
        switch model.kind {
        case .linux:
            guard model.source == .ready else { return "The disc is ejected when the installer restarts." }
            if model.preparing { return "Getting a runner registration token…" }
            if let problem = model.runnerProblem, model.accountProblem == nil { return problem }
            if model.password.isEmpty || model.accountProblem == nil {
                let keys = CloudInit.hostSSHKeyNames()
                let ssh = keys.isEmpty ? "" : " Adds your SSH key\(keys.count == 1 ? "" : "s")."
                let dl = model.cloudImage.isCached ? "Already downloaded." : "Downloads ~\(model.cloudImage.downloadMB) MB once."
                return dl + ssh
            }
            return model.accountProblem ?? ""
        case .macOS: return "Installs on first launch."
        case .container: return "Any image from Docker Hub or another registry; pulled on first launch."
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

/// Well-known images for the wizard's Popular menu. All are published for both
/// arm64 and x86_64 and start without extra configuration.
struct PopularImage: Identifiable {
    let title: String
    let image: String
    var ports: String? = nil
    var id: String { image }

    static let groups: [(String, [PopularImage])] = [
        ("Systems", [
            PopularImage(title: "Ubuntu", image: "ubuntu:latest"),
            PopularImage(title: "Debian", image: "debian:latest"),
            PopularImage(title: "Alpine", image: "alpine:latest"),
            PopularImage(title: "Fedora", image: "fedora:latest"),
        ]),
        ("Languages", [
            PopularImage(title: "Python", image: "python:3"),
            PopularImage(title: "Node.js", image: "node:lts"),
            PopularImage(title: "Go", image: "golang:latest"),
            PopularImage(title: "Rust", image: "rust:latest"),
            PopularImage(title: "Ruby", image: "ruby:latest"),
        ]),
        ("Servers", [
            PopularImage(title: "nginx web server", image: "nginx:latest", ports: "8080:80"),
            PopularImage(title: "Caddy web server", image: "caddy:latest", ports: "8080:80"),
        ]),
    ]
}
