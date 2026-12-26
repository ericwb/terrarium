import Foundation

/// Names this process after its machine in the Dock, ⌘-Tab and Force Quit.
///
/// Every copy of Terrarium has the same bundle, so macOS calls them all
/// "Terrarium". There is no public way to change that while running; browsers
/// use this same Launch Services call to name their helper processes. If it ever
/// goes away, the name simply stays "Terrarium".
enum DockName {
    private typealias CurrentASN = @convention(c) () -> Unmanaged<CFTypeRef>?
    private typealias SetInformation = @convention(c) (Int32, CFTypeRef, CFString, CFTypeRef, UnsafeMutableRawPointer?) -> OSStatus

    @discardableResult
    static func set(_ name: String) -> Bool {
        let path = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices"
        guard !name.isEmpty, let library = dlopen(path, RTLD_LAZY),
              let current = dlsym(library, "_LSGetCurrentApplicationASN"),
              let setInformation = dlsym(library, "_LSSetApplicationInformationItem"),
              let keySymbol = dlsym(library, "_kLSDisplayNameKey"),
              let asn = unsafeBitCast(current, to: CurrentASN.self)()?.takeUnretainedValue()
        else { return false }
        let key = keySymbol.assumingMemoryBound(to: CFString.self).pointee
        let thisSession: Int32 = -2   // kLSDefaultSessionID
        return unsafeBitCast(setInformation, to: SetInformation.self)(thisSession, asn, key, name as CFString, nil) == noErr
    }
}
