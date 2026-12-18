import AppKit
import Virtualization

/// The machine's screen, accepting files dragged from Finder. Dropped files are
/// copied into the machine's "dropped" shared folder (see VMSession.receiveDrop).
final class DropVMView: VZVirtualMachineView {
    var onDrop: (([URL]) -> Void)?
    private var highlighted = false { didSet { needsDisplay = true; highlight.isHidden = !highlighted } }
    private let highlight = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        highlight.wantsLayer = true
        highlight.layer?.borderWidth = 4
        highlight.layer?.borderColor = NSColor.controlAccentColor.cgColor
        highlight.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        highlight.isHidden = true
        highlight.autoresizingMask = [.width, .height]
        addSubview(highlight)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        highlight.frame = bounds
    }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onDrop != nil, !files(sender).isEmpty else { return [] }
        highlighted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { highlighted ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { highlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let urls = files(sender)
        guard !urls.isEmpty, let onDrop else { return false }
        onDrop(urls)
        return true
    }
}
