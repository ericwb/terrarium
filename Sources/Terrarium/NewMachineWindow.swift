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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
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
        window.fitContentAndCenter()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Start from an installer the user opened in Finder (.iso or .ipsw).
    func prefill(installer url: URL) {
        model.prefill(installer: url)
        window?.title = "New Virtual Machine"
    }

    /// The form's height changes with what you choose.
    func windowDidResize(_ notification: Notification) { window?.keepOnScreen() }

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
            let hostname = CloudInit.hostname(for: url.deletingPathExtension().lastPathComponent)
            // A runner needs its registration token before the seed is written.
            var runner: GitHubRunner.Setup?
            if m.isRunner, let target = GitHubRunner.Target(m.runnerTarget) {
                m.preparing = true
                defer { m.preparing = false }
                runner = try await GitHubRunner.prepare(target: target, labels: GitHubRunner.labels(m.runnerLabels),
                                                        name: hostname, token: m.runnerToken)
            }
            try MachineCreator.create(m, at: url, runner: runner)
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

    /// What to run, then how to set it up.
    enum Page { case choose, setUp }
    @Published var page = Page.choose

    /// Whether the first page has all it needs.
    var canContinue: Bool {
        switch kind {
        case .linux: return source == .ready || installMedia != nil
        case .macOS: return true
        case .container: return !image.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    func goOn() { if canContinue { page = .setUp } }

    /// The choice made on the first page: "Ubuntu with GNOME".
    var summary: String {
        switch kind {
        case .linux where source == .ready:
            if let d = effectiveDesktop { return "\(cloudImage.title) with \(d.name)" }
            return cloudImage.title
        case .linux, .macOS:
            return installMedia == nil ? "macOS" : "Install \(kind == .macOS ? "macOS" : "Linux")"
        case .container:
            return PopularImage.all.first { $0.image == image }?.title ?? Self.containerName(image)
        }
    }

    /// The rest of it, in small print.
    var summaryDetail: String {
        switch kind {
        case .linux where source == .ready:
            return isRunner ? "Runs GitHub Actions jobs on \(cloudImage.detail)" : desktops.isEmpty || effectiveDesktop != nil ? "Linux virtual machine" : "Linux virtual machine, shell only"
        case .linux: return installMedia?.lastPathComponent ?? ""
        case .macOS: return installMedia?.lastPathComponent ?? "Latest version"
        case .container: return image
        }
    }

    @Published var kind: MachineKind = .linux {
        didSet {
            installMedia = nil
            refreshName()
            suggestResources()
        }
    }
    @Published var source: LinuxSource = .ready { didSet { refreshName(); suggestResources() } }
    @Published var cloudImage: CloudImage = CloudImage.catalog[0] { didSet { refreshName(); suggestResources() } }
    /// nil: shell only.
    @Published var desktop: Desktop? { didSet { suggestResources() } }
    var desktops: [Desktop] { kind == .linux && source == .ready ? Desktop.available(for: cloudImage) : [] }
    /// The chosen desktop, if this distribution offers it.
    var effectiveDesktop: Desktop? { desktop.flatMap { desktops.contains($0) ? $0 : nil } }
    @Published var user = CloudInit.defaultUser()
    @Published var password = ""
    @Published var confirmPassword = ""
    @Published var name = ""
    @Published var cpus: Int
    @Published var memoryGiB: Int
    @Published var diskGiB: Int
    private var suggested: SuggestedResources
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
        page = .setUp               // the choice is made
        suggestName(isMac ? Self.macName(url) : Self.linuxName(url))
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

    init() {
        suggested = SuggestedResources.ideal(kind: .linux, image: CloudImage.catalog[0], desktop: nil).fitting()
        cpus = suggested.cpus
        memoryGiB = suggested.memoryGiB
        diskGiB = suggested.diskGiB
        refreshName()
    }

    /// Follows your choice of machine, except for values you set yourself.
    private func suggestResources() {
        let new = SuggestedResources.ideal(kind: kind, image: source == .ready ? cloudImage : nil,
                                           desktop: effectiveDesktop).fitting()
        if cpus == suggested.cpus { cpus = new.cpus }
        if memoryGiB == suggested.memoryGiB { memoryGiB = new.memoryGiB }
        if diskGiB == suggested.diskGiB { diskGiB = new.diskGiB }
        suggested = new
    }

    /// Fills in a popular image and its usual port mapping.
    func choose(_ p: PopularImage) {
        image = p.image
        // Replace the last image's suggested ports, but never ones you typed.
        let current = ports.trimmingCharacters(in: .whitespaces)
        if current.isEmpty || current == suggestedPorts {
            ports = p.ports ?? ""
            suggestedPorts = ports
        }
    }
    private var suggestedPorts = ""

    /// The card for a ready-made image.
    func choose(_ c: CloudImage) {
        cloudImage = c
        source = .ready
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
        if password.count < Self.minimumPassword { return PasswordStatus.short.rawValue }
        if password != confirmPassword { return "The passwords don’t match." }
        return nil
    }

    /// The one rule macOS has for its own accounts, and its words for it.
    static let minimumPassword = 4

    enum PasswordStatus: String {
        case short = "Use four characters or more"
        case weak = "Weak password"
        case different = "Passwords don’t match"
        case unconfirmed = "Verify the password"
        case match = "Passwords match"
    }

    /// How the password is coming along (nil before typing starts). A weak one is only
    /// a warning. The system itself never objects: cloud-init stores the hash.
    var passwordStatus: PasswordStatus? {
        if password.isEmpty { return nil }
        if password.count < Self.minimumPassword { return .short }
        // Still typing the same thing isn't a mismatch yet.
        if !password.hasPrefix(confirmPassword) { return .different }
        if password.count < 8 || (user.count > 2 && password.lowercased().contains(user.lowercased())) { return .weak }
        return password == confirmPassword ? .match : .unconfirmed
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
                c.desktop = effectiveDesktop?.rawValue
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

    private enum Field { case image, name, password }
    @FocusState private var focus: Field?

    /// The same on both pages, whatever is chosen, so cards and buttons stay put.
    static let size = CGSize(width: 760, height: 564)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.page {
            case .choose: choosePage
            case .setUp: setUpPage
            }
            Spacer(minLength: 0)
            buttons
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private var choosePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            choices
            switch model.kind {
            case .linux where model.source == .disc:
                bar { fileRow(label: "Disc image", placeholder: "\(Host.guestArchitecture) .iso", types: [UTType(filenameExtension: "iso") ?? .diskImage, .diskImage]) }
                if let warning = model.architectureWarning { warningLabel(warning).padding(.leading, 10) }
            case .linux: EmptyView()
            case .macOS:
                bar { fileRow(label: "Restore image", placeholder: "Latest macOS", types: [UTType(filenameExtension: "ipsw") ?? .data]) }
            case .container:
                bar {
                    TextField("Image", text: $model.image, prompt: Text("ubuntu:latest"))
                        .focused($focus, equals: .image).boxedField("Image", width: 300)
                }
            }
        }
        .padding([.horizontal, .top], 20)
    }

    /// A form row as wide as the cards above it.
    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(content: content)
            .labeledContentStyle(BarStyle())
            .padding(.horizontal, 10).frame(minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private struct BarStyle: LabeledContentStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack { configuration.label; Spacer(minLength: 20); configuration.content }
        }
    }

    private func warningLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange).font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var setUpPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding([.horizontal, .top], 20)
            switch model.kind {
            case .linux where model.source == .ready:
                columns {
                    machine
                    if model.isRunner { runner }
                } right: { account }
            case .linux, .macOS:
                VStack(alignment: .leading, spacing: 8) {
                    heading("Machine")
                    bar { nameField(width: 300) }
                }
                .padding(20)
            case .container:
                columns { machine } right: { containerOptions }
            }
            resources.padding(.horizontal, 20)
        }
        // Ready-made Linux only needs a password; elsewhere the name comes first.
        .onAppear { focus = model.kind == .linux && model.source == .ready ? .password : .name }
    }

    /// Two forms side by side. Grouped forms bring their own 20-point margins.
    private func columns<L: View, R: View>(@ViewBuilder _ left: () -> L, @ViewBuilder right: () -> R) -> some View {
        HStack(alignment: .top, spacing: -20) {
            form(left)
            form(right)
        }
    }

    private var buttons: some View {
        HStack {
            if model.page == .setUp {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if model.page == .choose {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Continue") { model.goOn() }.keyboardShortcut(.defaultAction).disabled(!model.canContinue)
            } else {
                if model.fromInstaller {
                    Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                } else {
                    Button("Back") { model.page = .choose }.keyboardShortcut(.cancelAction).disabled(model.preparing)
                }
                Button(model.fromInstaller || (model.kind == .linux && model.source == .ready) ? "Create & Start…" : "Create…", action: create).keyboardShortcut(.defaultAction).disabled(!model.canCreate)
            }
        }
        .padding([.horizontal, .bottom], 20)
    }

    private func form<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form(content: content)
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)   // sit on the window, like the cards
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: What to create

    /// The first page's choice, on top of the second.
    private var header: some View {
        HStack(spacing: 12) {
            ChoiceCard.Picture(art: headerArt).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.summary).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(model.summaryDetail).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 20)
            if let warning = model.architectureWarning { warningLabel(warning) }
        }
    }

    private var headerArt: CardArt {
        switch model.kind {
        case .linux where model.source == .ready:
            return DistroBrand.matching(model.cloudImage.id).map { .logo($0.logo, $0.color) } ?? .symbol("terminal")
        case .linux: return .disc
        case .macOS: return .symbol("apple.logo")
        case .container:
            return PopularImage.all.first { $0.image == model.image }.map { .logo($0.logo, $0.color) } ?? .symbol("shippingbox")
        }
    }

    /// Runs `choose`; a double-click goes on to the next page as well.
    private func pick(_ choose: () -> Void) {
        choose()
        if let e = NSApp.currentEvent, e.type == .leftMouseUp, e.clickCount == 2 { model.goOn() }
    }

    @ViewBuilder private var choices: some View {
        if Host.isAppleSilicon {   // macOS guests and containers need Apple silicon
            HStack(spacing: 10) {
                kindCard(.linux, "Linux", "terminal")
                kindCard(.macOS, "macOS", "apple.logo")
                kindCard(.container, "Container", "shippingbox")
            }
        }
        switch model.kind {
        case .linux:
            // Full rows: ten cards on Apple silicon, eleven on Intel (which adds Arch).
            grid("Distribution", columns: CloudImage.distributions.count < 10 ? 5 : 6) {
                ForEach(CloudImage.distributions) { newest in
                    let chosen = model.cloudImage.title == newest.title
                    let c = chosen ? model.cloudImage : newest   // keep the version you picked
                    let brand = DistroBrand.matching(c.id)
                    ChoiceCard(art: brand.map { .logo($0.logo, $0.color) } ?? .symbol("terminal"),
                               title: c.title,
                               selected: model.source == .ready && chosen) { pick { model.choose(c) } }
                        .help(c.name)
                }
                ChoiceCard(art: .disc, title: "Install from disc",
                           selected: model.source == .disc) { model.source = .disc }
                    .help("Install any \(Host.guestArchitecture) Linux from an .iso")
            }
            if !model.desktops.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    heading("Desktop")
                    HStack(spacing: 10) {
                        ForEach(model.desktops) { d in
                            ChoiceCard(art: .desktop(d, on: model.cloudImage), title: d.name,
                                       selected: model.effectiveDesktop == d, layout: .preview) { pick { model.desktop = d } }
                        }
                        ChoiceCard(art: .shell(model.cloudImage), title: "Shell only",
                                   selected: model.effectiveDesktop == nil, layout: .preview) { pick { model.desktop = nil } }
                    }
                }
            }
        case .macOS:
            EmptyView()
        case .container:
            grid("Image") {
                ForEach(PopularImage.all) { p in
                    ChoiceCard(art: .logo(p.logo, p.color), title: p.title,
                               selected: model.image == p.image) { pick { model.choose(p) } }
                        .help(p.image)
                }
                ChoiceCard(art: .symbol("shippingbox"), title: "Other image",
                           selected: !PopularImage.all.contains { $0.image == model.image }) {
                    if PopularImage.all.contains(where: { $0.image == model.image }) { model.image = "" }
                    focus = .image
                }
            }
        }
    }

    private func kindCard(_ kind: MachineKind, _ title: String, _ symbol: String) -> some View {
        ChoiceCard(art: .symbol(symbol), title: title, selected: model.kind == kind, layout: .wide) {
            if model.kind != kind { model.kind = kind }
        }
    }

    private func grid<Content: View>(_ heading: String, columns: Int = 6, @ViewBuilder _ cards: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            self.heading(heading)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10, content: cards)
        }
    }

    /// Looks like the section titles of the forms below.
    private func heading(_ text: String) -> some View {
        Text(text).font(.headline).padding(.leading, 10).accessibilityAddTraits(.isHeader)
    }

    // MARK: Its settings

    private func nameField(width: CGFloat = 200) -> some View {
        TextField("Name", text: $model.name).focused($focus, equals: .name).boxedField("Name", width: width)
    }

    private var machine: some View {
        Section("Machine") {
            nameField()
            if model.kind == .linux, !model.isRunner {   // the runner's is in the header
                if model.cloudImage.versions.count > 1 {
                    Picker("Version", selection: $model.cloudImage) {
                        ForEach(model.cloudImage.versions) { Text($0.detail).tag($0) }
                    }
                } else {
                    LabeledContent("Version", value: model.cloudImage.detail)
                }
            }
        }
    }

    private var account: some View {
        Section("Account") {
            TextField("User name", text: $model.user).boxedField("User name")
            SecureField("Password", text: $model.password, prompt: Text("For login and sudo"))
                .focused($focus, equals: .password).boxedField("Password")
            secureRow("Verify", $model.confirmPassword, prompt: "Type it again")
            passwordRow(model.passwordStatus)   // always there, so nothing moves when it changes
        }
    }

    private var runner: some View {
        Section("GitHub") {
            TextField("Register with", text: $model.runnerTarget, prompt: Text("owner/repo or organization")).boxedField("Register with")
            TextField("Labels", text: $model.runnerLabels, prompt: Text("terrarium")).boxedField("Labels")
            secureRow("Token", $model.runnerToken, prompt: "Optional: gets one with gh")
        }
    }

    private var containerOptions: some View {
        Section("Container") {
            TextField("Command", text: $model.command, prompt: Text("Image default")).boxedField("Command")
            TextField("Ports", text: $model.ports, prompt: Text("8080:80, 5432:5432")).boxedField("Ports")
        }
    }

    private func passwordRow(_ status: NewMachineModel.PasswordStatus?) -> some View {
        let (symbol, color): (String, Color) = switch status {
        case nil: ("info.circle", .secondary)   // nothing typed yet: just the rule
        case .weak: ("exclamationmark.triangle.fill", .orange)
        case .short, .different: ("xmark.circle.fill", .red)
        case .unconfirmed: ("ellipsis.circle", .secondary)
        case .match: ("checkmark.circle.fill", .green)
        }
        return Label((status ?? .short).rawValue, systemImage: symbol).foregroundStyle(color).font(.callout)
    }

    private func secureRow(_ label: String, _ text: Binding<String>, prompt: String) -> some View {
        SecureField(label, text: text, prompt: Text(prompt)).boxedField(label)
    }

    private var resources: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Resources")
            HStack(alignment: .top, spacing: 8) {
                ResourceCell(icon: .cpus, title: "CPUs") {
                    SizePicker(title: "CPUs", value: $model.cpus, choices: SizeChoices.cpus(current: model.cpus)) { "\($0)" }
                }
                ResourceCell(icon: .memory, title: "Memory") {
                    SizePicker(title: "Memory", value: $model.memoryGiB, choices: SizeChoices.memoryGiB(current: model.memoryGiB))
                }
                if model.kind != .container {
                    let sizes = SizeChoices.diskGiB(current: model.diskGiB, drive: SizeChoices.driveGiB())
                    ResourceCell(icon: .disk, title: "Disk") {
                        SizeField(title: "Disk size in GB", value: $model.diskGiB, range: 8...max(8, SizeChoices.driveGiB()), choices: sizes)
                    } control: {
                        SizeSlider(title: "Disk", value: $model.diskGiB, choices: sizes)
                            .frame(width: 140)
                            .help("The most it can hold. It takes up room on your Mac only as it fills.")
                    }
                }
                let share = model.kind == .container ? "Mount home at /host" : "Share my home folder"
                ResourceCell(icon: .home, title: share) {
                    Toggle(share, isOn: $model.shareHome).toggleStyle(.switch).controlSize(.small)
                        .help(model.kind == .container ? "Mounts your home folder at /host" : "Lets the machine use your home folder")
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }

    private var hint: String {
        switch model.kind {
        case .linux:
            guard model.source == .ready else { return "The disc is ejected when the installer restarts." }
            if model.preparing { return "Getting a runner registration token…" }
            if let problem = model.runnerProblem, model.accountProblem == nil { return problem }
            if model.password.isEmpty || CloudInit.isValidUser(model.user) {   // the form shows password problems
                return model.cloudImage.isCached ? "" : "Downloads ~\(model.cloudImage.downloadMB) MB once."
            }
            return model.accountProblem ?? ""
        case .macOS, .container: return ""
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

/// Well-known images for the wizard's container cards. All are published for both
/// arm64 and x86_64 and start without extra configuration.
struct PopularImage: Identifiable {
    let title: String
    let image: String
    let logo: String       // file name in Resources/Logos, without .png
    let rgb: UInt32        // the brand's color
    var ports: String? = nil
    var id: String { image }

    var color: NSColor { NSColor(rgb: rgb) }

    static let all: [PopularImage] = [
        PopularImage(title: "Ubuntu", image: "ubuntu:latest", logo: "ubuntu", rgb: 0xE95420),
        PopularImage(title: "Debian", image: "debian:latest", logo: "debian", rgb: 0xA81D33),
        PopularImage(title: "Alpine", image: "alpine:latest", logo: "alpinelinux", rgb: 0x0D597F),
        PopularImage(title: "Fedora", image: "fedora:latest", logo: "fedora", rgb: 0x51A2DA),
        PopularImage(title: "Python", image: "python:3", logo: "python", rgb: 0x3776AB),
        PopularImage(title: "Node.js", image: "node:lts", logo: "nodedotjs", rgb: 0x5FA04E),
        PopularImage(title: "Go", image: "golang:latest", logo: "go", rgb: 0x00ADD8),
        PopularImage(title: "Rust", image: "rust:latest", logo: "rust", rgb: 0x000000),
        PopularImage(title: "Ruby", image: "ruby:latest", logo: "ruby", rgb: 0xCC342D),
        PopularImage(title: "nginx", image: "nginx:latest", logo: "nginx", rgb: 0x009639, ports: "8080:80"),
        PopularImage(title: "Caddy", image: "caddy:latest", logo: "caddy", rgb: 0x1F88C0, ports: "8080:80"),
    ]
}
