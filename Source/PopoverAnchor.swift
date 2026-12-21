import AppKit

/// A status button can leave the screen when the menu bar auto-hides.
/// Give AppKit a stationary positioning view for the lifetime of this popover.
@MainActor
final class PopoverAnchor: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        setAccessibilityElement(false)
    }

    func present(_ popover: NSPopover, at buttonFrame: NSRect) {
        guard let view = contentView else { return }
        setFrame(buttonFrame, display: false)
        orderFront(nil)
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        if !popover.isShown { orderOut(nil) }
    }
}
