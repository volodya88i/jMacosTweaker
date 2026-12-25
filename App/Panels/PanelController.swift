import AppKit
import SwiftUI

/// A native popover under a status item. It gets the system material, and Liquid Glass on macOS 26 and later.
/// Content is created on open and released on close, so a closed popover costs nothing and holds no sampling demand.
@MainActor
final class PanelController: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private var openModule: Module?
    /// A click on the item that owns an open popover closes it on mouse down, before the item's action runs on mouse up.
    /// Without this, that same click would open it again at once.
    private var lastClose: (module: Module?, time: TimeInterval)?

    /// The mouse went down before or as the popover closed, so this is the click that closed it.
    nonisolated static func closedByClick(pressedAt: TimeInterval?, closedAt: TimeInterval) -> Bool {
        pressedAt.map { closedAt >= $0 - 0.05 } ?? false
    }

    /// When the mouse button went down, if the current event is its release.
    private var pressedAt: TimeInterval? {
        guard NSApp.currentEvent?.type == .leftMouseUp else { return nil }
        return ProcessInfo.processInfo.systemUptime - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
    }

    func toggle<Content: View>(module: Module?, anchor: NSView, solid: Bool, @ViewBuilder content: () -> Content) {
        if let popover, popover.isShown {
            let same = openModule == module
            close()
            if same { return }
        } else if let lastClose, lastClose.module == module, Self.closedByClick(pressedAt: pressedAt, closedAt: lastClose.time) {
            self.lastClose = nil
            return
        }
        open(module: module, anchor: anchor, solid: solid, content: content())
    }

    private func open(module: Module?, anchor: NSView, solid: Bool, content: some View) {
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = [.preferredContentSize]
        let popover = NSPopover()
        popover.contentViewController = controller
        // A solid page color reaches into the arrow. Without one the popover keeps the system material.
        popover.hasFullSizeContent = solid
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.delegate = self
        self.popover = popover
        openModule = module
        NSApp.activate()
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func close() {
        popover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        lastClose = (openModule, ProcessInfo.processInfo.systemUptime)
        closed.contentViewController = nil
        popover = nil
        openModule = nil
    }
}
