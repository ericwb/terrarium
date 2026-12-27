import AppKit

/// Makes a machine file from the New Machine window's choices, or from
/// `terrarium new`, which fills in the same model.
@MainActor
enum MachineCreator {
    @discardableResult
    static func create(_ m: NewMachineModel, at url: URL, runner: GitHubRunner.Setup? = nil) throws -> MachineBundle {
        let config = m.config()
        let bundle = try MachineBundle.create(at: url, config: config)
        if config.cloudImage != nil {
            var seed = CloudInit(family: m.cloudImage.family, user: m.user, password: m.password,
                                 hostname: CloudInit.hostname(for: bundle.displayName), instanceID: config.id)
            seed.runner = runner
            seed.desktopScript = m.effectiveDesktop?.script(for: m.cloudImage)
            try seed.writeSeed(to: bundle.file("seed.iso"))
        }
        // Give the new file a placeholder icon until it has a screen to show.
        let icon = PreviewTileView.render(image: nil, kind: config.kind, brand: DistroBrand.of(config), state: nil, size: 512)
        NSWorkspace.shared.setIcon(icon, forFile: url.path, options: [])
        QuickLookCard.write(for: bundle)
        return bundle
    }
}
