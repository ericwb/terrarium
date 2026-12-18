import AppKit

enum SessionState {
    case preparing   // installing, downloading, pulling
    case running
    case paused
    case stopping
    case stopped
}

/// One running machine. A Terrarium process hosts at most one session, so every
/// running machine gets its own Dock icon.
@MainActor
protocol MachineSession: AnyObject {
    var bundle: MachineBundle { get }
    var window: NSWindow { get }
    var state: SessionState { get }
    /// Called whenever `state` changes.
    var onStateChange: ((SessionState) -> Void)? { get set }
    /// Called when the machine stops for good (guest shut down, process exited).
    var onFinished: ((_ keepWindowOpen: Bool) -> Void)? { get set }

    func start()
    /// Stop (or suspend) the machine because the user quit Terrarium.
    func prepareToQuit(_ done: @escaping () -> Void)
    /// The current screen contents, for the Dock and Finder icons.
    func snapshot() -> CGImage?
    /// Items for the Machine menu.
    func machineMenuItems() -> [NSMenuItem]
    /// Does what the `terrarium stop/suspend` command asked for.
    func perform(_ action: RemoteAction)
    /// Saves new settings, applying what it can live and restarting for the rest.
    func applySettings(_ config: MachineConfig)
}

extension NSMenuItem {
    convenience init(title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
                     enabled: Bool = true, action: @escaping () -> Void) {
        self.init(title: title, action: #selector(ClosureTarget.fire(_:)), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        let target = ClosureTarget(action)
        self.target = target
        representedObject = target   // keep the target alive
        isEnabled = enabled
    }
}

final class ClosureTarget: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire(_ sender: Any?) { action() }
}
