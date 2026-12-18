import AppKit

MainActor.assumeIsolated {
    // `terrarium list`, `terrarium start …`: run the command and exit.
    if let code = TerrariumCLI.run(CommandLine.arguments) {
        exit(code)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
