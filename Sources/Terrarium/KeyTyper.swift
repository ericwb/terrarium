import AppKit
import Virtualization

/// Types text into a virtual machine as key presses, for guests that can't
/// share the clipboard: text consoles, installers, macOS guests.
/// The guest sees a US keyboard: each character becomes the key that makes it
/// on the US layout (plus Shift), whatever the Mac's own layout is.
enum KeyTyper {
    struct Stroke: Equatable {
        let keyCode: UInt16
        let shift: Bool
        let character: Character
    }

    // macOS virtual key codes (kVK_ANSI_*) for the US layout.
    private static let plain: [Character: UInt16] = {
        var m: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, " ": 49, "`": 50,
        ]
        m["\n"] = 36   // Return
        m["\t"] = 48   // Tab
        return m
    }()
    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    /// The key presses for `text`, and how many characters have no US key (skipped).
    static func strokes(for text: String) -> (strokes: [Stroke], skipped: Int) {
        var out: [Stroke] = [], skipped = 0
        // "\r\n" is one Character in Swift; normalize line endings to "\n".
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for ch in normalized {
            if let code = plain[ch] {
                out.append(Stroke(keyCode: code, shift: false, character: ch))
            } else if ch.isUppercase, ch.isASCII, let code = plain[Character(ch.lowercased())] {
                out.append(Stroke(keyCode: code, shift: true, character: ch))
            } else if let base = shifted[ch], let code = plain[base] {
                out.append(Stroke(keyCode: code, shift: true, character: ch))
            } else {
                skipped += 1
            }
        }
        return (out, skipped)
    }

    // MARK: - Sending

    /// Whether `vm` can be typed into (it's running).
    static func isAvailable(for vm: VZVirtualMachine?) -> Bool { vm?.state == .running }

    /// Sends `strokes` to the machine's view as key events, paced so the guest
    /// keeps up. The view forwards them to the guest's keyboard whether or not
    /// its window is in front.
    @MainActor
    static func type(_ strokes: [Stroke], into view: VZVirtualMachineView, isCancelled: @escaping () -> Bool = { false }) async {
        func send(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags, _ chars: String) {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                           characters: chars, charactersIgnoringModifiers: chars,
                                           isARepeat: false, keyCode: code) else { return }
            switch type {
            case .keyDown: view.keyDown(with: e)
            case .keyUp: view.keyUp(with: e)
            default: view.flagsChanged(with: e)
            }
        }
        // Left Shift as the hardware reports it: the view tells which modifier
        // changed from the device-dependent bits (NX_DEVICELSHIFTKEYMASK = 0x2,
        // and 0x100, which every real key event carries).
        let shiftKey: UInt16 = 56
        let base = NSEvent.ModifierFlags(rawValue: 0x100)
        let shifted = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 0x100 | 0x2)
        for s in strokes {
            if isCancelled() { break }
            let chars = String(s.character)
            let flags = s.shift ? shifted : base
            if s.shift { send(.flagsChanged, shiftKey, shifted, "") }
            send(.keyDown, s.keyCode, flags, chars)
            try? await Task.sleep(nanoseconds: 6_000_000)
            send(.keyUp, s.keyCode, flags, chars)
            if s.shift { send(.flagsChanged, shiftKey, base, "") }
            try? await Task.sleep(nanoseconds: 6_000_000)
        }
    }
}
