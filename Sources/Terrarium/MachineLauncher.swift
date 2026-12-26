import AppKit

/// Starts a machine in a Terrarium of its own whose Dock icon has the machine's name.
///
/// The Dock takes an icon's label from the app that was opened and never updates
/// it. So Terrarium is opened through "Ubuntu 26.04.app": a folder with nothing
/// but a link to this app's contents. macOS follows the link and runs the real
/// app, with its signature, settings and permissions; only the label differs.
enum MachineLauncher {
    /// Tells the new process to run the machine itself instead of launching again.
    static let flag = "--named"

    /// In the temporary folder, where macOS doesn't look for apps. Anywhere else, a
    /// running machine's alias would become the app that opens .terra files.
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("terrarium-dock") }

    /// Makes "<folder>/<machine id>/<machine name>.app", replacing an earlier one.
    static func makeAlias(named name: String, id: String, app: URL, in folder: URL = folder) throws -> URL {
        let fm = FileManager.default
        let own = folder.appendingPathComponent(id)
        try? fm.removeItem(at: own)
        var alias = own.appendingPathComponent(name + ".app")
        try fm.createDirectory(at: alias, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: alias.appendingPathComponent("Contents"),
                                  withDestinationURL: app.appendingPathComponent("Contents"))
        var hidden = URLResourceValues()
        hidden.hasHiddenExtension = true   // no ".app" in the label, whatever Finder's settings
        try? alias.setResourceValues(hidden)
        return alias
    }

    /// Deletes only the folder and its link, never what the link points to.
    static func removeAlias(id: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id))
    }

    /// `done` gets an error if the machine's process couldn't be started. Called on any thread.
    static func launch(_ machine: MachineBundle, app: URL, activates: Bool, done: @escaping @Sendable (Error?) -> Void) {
        let alias: URL
        do { alias = try makeAlias(named: machine.displayName, id: machine.config.id, app: app) } catch { done(error); return }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = ["--open", machine.url.path, flag]
        config.createsNewApplicationInstance = true
        config.activates = activates
        config.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: alias, configuration: config) { _, error in done(error) }
    }
}
