import Foundation

public struct TweakOption: Hashable, Sendable {
    public let title: String
    /// One per key. Nil leaves the key unset.
    public let values: [TweakValue?]

    public init(_ title: String, _ values: [TweakValue?]) {
        self.title = title
        self.values = values
    }
}

/// When a change shows.
public enum TweakEffect: Hashable, Sendable {
    case now
    /// The app restarts the Dock or the Finder itself.
    case restartsDock
    case restartsFinder
    /// Apps read it as they start.
    case reopenApps
    case logOut
}

public enum TweakCategory: String, CaseIterable, Identifiable, Sendable {
    case speed, dock, finder, windows, keyboard, screenshots, experimental

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .speed: "Faster feel"
        case .dock: "Dock and menu bar"
        case .finder: "Finder"
        case .windows: "Windows and saving"
        case .keyboard: "Keyboard"
        case .screenshots: "Screenshots"
        case .experimental: "Experimental"
        }
    }
}

/// A preference macOS reads but System Settings does not offer, or offers with less range.
public struct Tweak: Hashable, Identifiable, Sendable {
    public let id: String
    public let category: TweakCategory
    public let symbol: String
    public let title: String
    public let detail: String
    public let effect: TweakEffect
    public let keys: [PreferenceKey]
    /// The first is always the macOS default.
    public let options: [TweakOption]

    public var isSwitch: Bool { options.count == 2 }

    init(
        _ id: String, _ category: TweakCategory, _ symbol: String, _ title: String, _ detail: String, _ effect: TweakEffect,
        keys: [PreferenceKey], options: [TweakOption]
    ) {
        self.id = id
        self.category = category
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.effect = effect
        self.keys = keys
        self.options = [TweakOption("Default", keys.map { _ in nil })] + options
    }

    init(
        _ id: String, _ category: TweakCategory, _ symbol: String, _ title: String, _ detail: String, _ effect: TweakEffect,
        on: [(PreferenceKey, TweakValue)]
    ) {
        self.init(id, category, symbol, title, detail, effect, keys: on.map(\.0), options: [TweakOption("On", on.map(\.1))])
    }
}

/// Only keys found in the system's own binaries on macOS 27.3 are listed. Many tweaks passed around online are gone from
/// macOS: `showhidden` and `scroll-to-open` no longer appear in the Dock at all, and the switches that turned off Liquid
/// Glass and menu icons in macOS 26 (`com.apple.SwiftUI.DisableSolarium`, `NSMenuEnableActionImages`) are gone too.
public enum TweakCatalog {
    private static let dock = "com.apple.dock"
    private static let finder = "com.apple.finder"
    private static let global = PreferenceKey.global

    public static func inCategory(_ category: TweakCategory) -> [Tweak] {
        all.filter { $0.category == category }
    }

    public static let all: [Tweak] = [
        // Faster feel
        Tweak("speed.dock-delay", .speed, "dock.arrow.up.rectangle", "Show a hidden Dock at once",
              "Removes the wait before a hidden Dock appears, and shortens its slide.", .restartsDock,
              on: [(PreferenceKey(dock, "autohide-delay"), .double(0)), (PreferenceKey(dock, "autohide-time-modifier"), .double(0.25))]),
        Tweak("speed.window-animation", .speed, "macwindow.badge.plus", "Open windows without the zoom",
              "New windows appear at once instead of growing into place.", .reopenApps,
              on: [(PreferenceKey(global, "NSAutomaticWindowAnimationsEnabled"), .bool(false))]),
        Tweak("speed.sheets", .speed, "rectangle.topthird.inset.filled", "Instant save and print sheets",
              "Panels that slide out of a window open without the slide.", .reopenApps,
              on: [(PreferenceKey(global, "NSWindowResizeTime"), .double(0.001))]),
        Tweak("speed.finder-animation", .speed, "folder.badge.gearshape", "No Finder animations",
              "Opening folders, info windows and the desktop stops animating.", .restartsFinder,
              on: [(PreferenceKey(finder, "DisableAllAnimations"), .bool(true))]),
        Tweak("speed.scroll", .speed, "arrow.up.and.down", "Jump when scrolling with keys",
              "Page Up, Page Down and Space move at once instead of gliding.", .reopenApps,
              on: [(PreferenceKey(global, "NSScrollAnimationEnabled"), .bool(false))]),
        Tweak("speed.tooltips", .speed, "text.bubble", "Quicker tooltips",
              "Help tags appear after a third of a second.", .reopenApps,
              on: [(PreferenceKey(global, "NSInitialToolTipDelay"), .int(300))]),

        Tweak("speed.springing", .speed, "folder.badge.plus", "Folders open sooner while dragging",
              "Hold a file over a folder and it opens almost at once.", .restartsFinder,
              on: [(PreferenceKey(global, "com.apple.springing.delay"), .double(0.15))]),
        Tweak("speed.space-edge", .speed, "rectangle.2.swap", "Quicker move to the next Space",
              "Shortens the wait when you push a window against the edge of the screen.", .restartsDock,
              on: [(PreferenceKey(dock, "workspaces-edge-delay"), .double(0.15))]),
        Tweak("speed.focus-ring", .speed, "rectangle.dashed", "No focus ring animation",
              "The outline around a text field appears without shrinking into place.", .reopenApps,
              on: [(PreferenceKey(global, "NSUseAnimatedFocusRing"), .bool(false))]),

        // Dock and menu bar
        Tweak("menubar.spacing", .dock, "menubar.rectangle", "Menu bar spacing",
              "Fits more icons beside the notch by bringing them closer together.", .logOut,
              keys: [PreferenceKey(global, "NSStatusItemSpacing", currentHost: true), PreferenceKey(global, "NSStatusItemSelectionPadding", currentHost: true)],
              options: [TweakOption("Compact", [.int(10), .int(8)]), TweakOption("Tight", [.int(6), .int(4)])]),
        Tweak("dock.running", .dock, "dock.rectangle", "Only running apps in the Dock",
              "Turns the Dock into a list of what is open. Your pinned apps come back when you turn this off.", .restartsDock,
              on: [(PreferenceKey(dock, "static-only"), .bool(true))]),
        Tweak("dock.bounce", .dock, "arrow.up.and.down.circle", "No bouncing icons",
              "Apps that want attention stop jumping in the Dock.", .restartsDock,
              on: [(PreferenceKey(dock, "no-bouncing"), .bool(true))]),
        Tweak("dock.lock-size", .dock, "lock.rectangle", "Lock the Dock's size",
              "Dragging the divider no longer resizes the Dock by accident.", .restartsDock,
              on: [(PreferenceKey(dock, "size-immutable"), .bool(true))]),
        Tweak("dock.lock-contents", .dock, "lock", "Lock the icons in the Dock",
              "Nothing can be added, moved or dragged out by accident.", .restartsDock,
              on: [(PreferenceKey(dock, "contents-immutable"), .bool(true))]),
        Tweak("dock.minimize", .dock, "arrow.down.right.and.arrow.up.left", "Minimize effect",
              "Suck is an old effect that System Settings does not mention. Scale is the lightest.", .restartsDock,
              keys: [PreferenceKey(dock, "mineffect")], options: [TweakOption("Scale", [.string("scale")]), TweakOption("Suck", [.string("suck")])]),
        Tweak("dock.stack-highlight", .dock, "square.grid.3x3.middle.filled", "Highlight in Dock folders",
              "Marks the item under the pointer when a folder in the Dock is open.", .restartsDock,
              on: [(PreferenceKey(dock, "mouse-over-hilite-stack"), .bool(true))]),

        // Finder
        Tweak("finder.hidden", .finder, "eye", "Show hidden files",
              "The same as pressing Command-Shift-Period, but it stays on.", .restartsFinder,
              on: [(PreferenceKey(finder, "AppleShowAllFiles"), .bool(true))]),
        Tweak("finder.title-path", .finder, "text.alignleft", "Full path in the title bar",
              "Shows where a folder is, not only its name.", .restartsFinder,
              on: [(PreferenceKey(finder, "_FXShowPosixPathInTitle"), .bool(true))]),
        Tweak("finder.path-bar", .finder, "point.topleft.down.to.point.bottomright.curvepath", "Path bar",
              "The row of folders at the bottom of every window.", .restartsFinder,
              on: [(PreferenceKey(finder, "ShowPathbar"), .bool(true))]),
        Tweak("finder.status-bar", .finder, "info.bubble", "Status bar",
              "Item count and free space at the bottom of every window.", .restartsFinder,
              on: [(PreferenceKey(finder, "ShowStatusBar"), .bool(true))]),
        Tweak("finder.folders-first", .finder, "folder", "Folders before files",
              "Keeps folders on top when sorting by name.", .restartsFinder,
              on: [(PreferenceKey(finder, "_FXSortFoldersFirst"), .bool(true))]),
        Tweak("finder.search-here", .finder, "magnifyingglass", "Search the current folder first",
              "Finder search starts in the folder you are looking at, not in the whole Mac.", .restartsFinder,
              on: [(PreferenceKey(finder, "FXDefaultSearchScope"), .string("SCcf"))]),
        Tweak("finder.extension-warning", .finder, "doc.badge.ellipsis", "No warning when changing an extension",
              "Renaming notes.txt to notes.md stops asking whether you are sure.", .restartsFinder,
              on: [(PreferenceKey(finder, "FXEnableExtensionChangeWarning"), .bool(false))]),
        Tweak("finder.trash-warning", .finder, "trash", "Empty the Trash without asking",
              "Skips the question. Emptied files cannot be brought back.", .restartsFinder,
              on: [(PreferenceKey(finder, "WarnOnEmptyTrash"), .bool(false))]),
        Tweak("finder.columns", .finder, "rectangle.split.3x1", "Columns as wide as their names",
              "Column view fits each column to its longest file name.", .restartsFinder,
              on: [(PreferenceKey(finder, "_FXEnableColumnAutoSizing"), .bool(true))]),
        Tweak("finder.desktop-folders", .finder, "menubar.dock.rectangle", "Folders first on the desktop",
              "Keeps folders on top there too. The Finder treats the desktop separately.", .restartsFinder,
              on: [(PreferenceKey(finder, "_FXSortFoldersFirstOnDesktop"), .bool(true))]),
        Tweak("finder.hide-desktop", .finder, "eye.slash", "Hide everything on the desktop",
              "A clean desktop for screen sharing. The files stay in the Desktop folder.", .restartsFinder,
              on: [(PreferenceKey(finder, "CreateDesktop"), .bool(false))]),
        Tweak("finder.quit", .finder, "power", "Quit item in the Finder menu",
              "Lets you quit the Finder like any app. The desktop disappears until it opens again.", .restartsFinder,
              on: [(PreferenceKey(finder, "QuitMenuItem"), .bool(true))]),
        Tweak("finder.ds-store", .finder, "externaldrive.connected.to.line.below", "No .DS_Store files on network drives",
              "Stops the Finder from leaving its layout files on shared folders.", .logOut,
              on: [(PreferenceKey("com.apple.desktopservices", "DSDontWriteNetworkStores"), .bool(true))]),

        // Windows and saving
        Tweak("windows.drag", .windows, "hand.draw", "Move a window from anywhere",
              "Hold Control and Command and drag any part of a window.", .reopenApps,
              on: [(PreferenceKey(global, "NSWindowShouldDragOnGesture"), .bool(true))]),
        Tweak("windows.save-panel", .windows, "square.and.arrow.down", "Full save dialog every time",
              "Save dialogs open with the whole folder browser instead of one line.", .reopenApps,
              on: [(PreferenceKey(global, "NSNavPanelExpandedStateForSaveMode"), .bool(true))]),
        Tweak("windows.save-local", .windows, "internaldrive", "Save to this Mac, not to iCloud",
              "New documents suggest a local folder first.", .reopenApps,
              on: [(PreferenceKey(global, "NSDocumentSaveNewDocumentsToCloud"), .bool(false))]),

        // Keyboard
        Tweak("keyboard.repeat-keys", .keyboard, "character.cursor.ibeam", "Hold a key to repeat it",
              "Repeats the letter instead of showing the accent menu. Useful for games and code editors.", .reopenApps,
              on: [(PreferenceKey(global, "ApplePressAndHoldEnabled"), .bool(false))]),
        Tweak("keyboard.repeat-rate", .keyboard, "repeat", "Key repeat speed",
              "Fast is the most System Settings allows. Fastest goes beyond it.", .logOut,
              keys: [PreferenceKey(global, "KeyRepeat"), PreferenceKey(global, "InitialKeyRepeat")],
              options: [TweakOption("Fast", [.int(2), .int(15)]), TweakOption("Fastest", [.int(1), .int(10)])]),

        // Screenshots
        Tweak("screenshots.format", .screenshots, "photo", "Screenshot format",
              "JPEG and HEIC files are several times smaller than PNG.", .now,
              keys: [PreferenceKey("com.apple.screencapture", "type")],
              options: [TweakOption("JPEG", [.string("jpg")]), TweakOption("HEIC", [.string("heic")]), TweakOption("PDF", [.string("pdf")])]),

        // Experimental: macOS still reads these, but how much they change depends on the app or the screen.
        Tweak("experimental.font-smoothing", .experimental, "textformat", "Text thickness",
              "Makes letters thinner or bolder. Shows most on external screens that are not Retina.", .logOut,
              keys: [PreferenceKey(global, "AppleFontSmoothing", currentHost: true)],
              options: [TweakOption("Thinnest", [.int(0)]), TweakOption("Light", [.int(1)]), TweakOption("Bold", [.int(3)])]),
        Tweak("experimental.rubberband", .experimental, "arrow.down.to.line", "No bounce at the end of a page",
              "Scrolling stops dead at the edge. Browsers have their own setting for this.", .reopenApps,
              on: [(PreferenceKey(global, "NSScrollViewRubberbanding"), .int(0))]),
        Tweak("experimental.termination", .experimental, "app.badge.checkmark", "Do not quit idle apps",
              "macOS quietly ends some apps that have no open windows, such as Preview. This keeps them running.", .reopenApps,
              on: [(PreferenceKey(global, "NSDisableAutomaticTermination"), .bool(true))]),
        Tweak("experimental.crash-dialog", .experimental, "exclamationmark.bubble", "No “quit unexpectedly” windows",
              "Crashed apps close without the window. Reports are still written.", .now,
              on: [(PreferenceKey("com.apple.CrashReporter", "DialogType"), .string("none"))])
    ]
}
