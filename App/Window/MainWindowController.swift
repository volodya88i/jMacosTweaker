import AppKit
import Core
import SwiftUI

/// The main window. Its content is released on close, which removes all of its sampling demand.
/// SwiftUI owns the toolbar and subtitle through scene bridging, so pages declare them the native way. The title is set
/// here: in an AppKit-hosted split view SwiftUI does not bridge `navigationTitle` and leaves the window "Untitled".
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let context: AppContext
    private var window: NSWindow?

    init(context: AppContext) {
        self.context = context
        super.init()
        context.toggleSidebar = { [weak self] in self?.toggleSidebar() }
    }

    func show() {
        if window == nil { window = makeWindow() }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeWindow() -> NSWindow {
        let controller = NSHostingController(rootView: RootView(context: context))
        controller.sceneBridgingOptions = [.toolbars]
        // The window has fixed minimum and a free size, so SwiftUI need not measure the whole page for size constraints.
        // With the default options it did so on every update: about a tenth of the window's CPU time.
        controller.sizingOptions = []
        let window = MainWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "jMacosTweaker"
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1080, height: 740))
        window.delegate = self
        window.center()
        // The frame is kept in the app's own preferences, which a test run with `--settings-suite` must leave alone.
        if !CommandLine.arguments.contains("--settings-suite") { window.setFrameAutosaveName("main.v2") }
        growToMinimum(window)
        context.sidebar.windowResized(to: window.frame.width, needed: Tokens.Size.sidebarNeeds)
        addSidebarButton(to: window)
        trackTitle(of: window)
        trackSurfaces(of: window)
        return window
    }

    /// A frame saved by a version without a working minimum is brought back up to it.
    private func growToMinimum(_ window: NSWindow) {
        let minimum = Tokens.Size.windowMinimum
        guard window.frame.width < minimum.width || window.frame.height < minimum.height else { return }
        var frame = window.frame
        frame.size = NSSize(width: max(frame.width, minimum.width), height: max(frame.height, minimum.height))
        // Grows downward, as a drag of the lower right corner would.
        frame.origin.y -= frame.height - window.frame.height
        window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true)
    }

    // MARK: Sidebar

    private static let sidebarAnimation = 0.35
    /// Set while the window grows to make room, so the widths on the way do not count as too narrow.
    private var isMakingRoom = false

    /// Beside the window buttons and part of the frame, so it stays in one place while the sidebar moves. As a toolbar
    /// item it belonged to the page and moved along with it.
    private func addSidebarButton(to window: NSWindow) {
        let title = String(localized: "Show or Hide Sidebar")
        // The color is part of the image: a bordered button in the title bar ignores its tint and uses the accent color.
        let look = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium).applying(.init(paletteColors: [.secondaryLabelColor]))
        let image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: title)?.withSymbolConfiguration(look) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(sidebarButtonPressed))
        button.bezelStyle = .toolbar
        button.toolTip = title
        button.translatesAutoresizingMaskIntoConstraints = false
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 44, height: 28))
        holder.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: holder.centerYAnchor)
        ])
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = holder
        accessory.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(accessory)
    }

    @objc private func sidebarButtonPressed() {
        toggleSidebar()
    }

    private func toggleSidebar() {
        if context.sidebar.isVisible {
            setSidebar { $0.hide() }
        } else {
            if let window, window.frame.width < Tokens.Size.sidebarNeeds { makeRoom(in: window) }
            setSidebar { $0.show() }
        }
        context.settings.hidesSidebar = context.sidebar.isHiddenByUser
    }

    private func setSidebar(_ change: (inout SidebarState) -> Void) {
        var state = context.sidebar
        change(&state)
        guard state != context.sidebar else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            context.sidebar = state
        } else {
            withAnimation(.smooth(duration: Self.sidebarAnimation)) { context.sidebar = state }
        }
    }

    /// Widens the window to the right along with the sidebar, or to the left where the screen ends.
    private func makeRoom(in window: NSWindow) {
        var frame = window.frame
        frame.size.width = Tokens.Size.sidebarNeeds
        if let screen = window.screen?.visibleFrame { frame.origin.x = max(min(frame.minX, screen.maxX - frame.width), screen.minX) }
        isMakingRoom = true
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.sidebarAnimation
            // Ahead of the sidebar all the way, or the page would be cut off at the right for a moment.
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.9, 0.3, 1)
            window.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.isMakingRoom = false }
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard !isMakingRoom, let window else { return }
        setSidebar { $0.windowResized(to: window.frame.width, needed: Tokens.Size.sidebarNeeds) }
    }

    /// Follows the selected section. Re-arms after each change, so nothing polls.
    private func trackTitle(of window: NSWindow) {
        window.title = withObservationTracking {
            context.section.title
        } onChange: { [weak self, weak window] in
            Task { @MainActor in
                guard let self, let window, self.window === window else { return }
                self.trackTitle(of: window)
            }
        }
    }

    /// Fits what AppKit draws itself to the Darker and OLED colors: the window behind the page, and the title bar over
    /// Sensors. The list there does not scroll under the title bar, so that gets an opaque fill, gray on a black page.
    private func trackSurfaces(of window: NSWindow) {
        let (page, clearTitleBar) = withObservationTracking {
            (context.surfaces?.page, context.surfaces != nil && context.section == .sensors)
        } onChange: { [weak self, weak window] in
            Task { @MainActor in
                guard let self, let window, self.window === window else { return }
                self.trackSurfaces(of: window)
            }
        }
        window.backgroundColor = page.map { NSColor($0) } ?? .windowBackgroundColor
        window.titlebarAppearsTransparent = clearTitleBar
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

/// Holds its minimum size. The hosting controller has empty `sizingOptions`, and SwiftUI then sets the minimum back to
/// zero on every layout, so a value set once is lost and the window could be made smaller than its columns.
private final class MainWindow: NSWindow {
    override var minSize: NSSize {
        get { Tokens.Size.windowMinimum }
        set { super.minSize = Tokens.Size.windowMinimum }
    }

    /// The same limit: the content view fills the whole window, title bar included.
    override var contentMinSize: NSSize {
        get { Tokens.Size.windowMinimum }
        set { super.contentMinSize = Tokens.Size.windowMinimum }
    }
}
