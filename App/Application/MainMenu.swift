import AppKit

/// Where the project lives. Opened only when someone clicks a link or a menu item.
enum ProjectLinks {
    static let source = URL(string: "https://github.com/volodya88i/jMacosTweaker")!
    static let help = source.appending(path: "blob/main/README.md")
    static let issues = source.appending(path: "issues")
}

/// The menus shown while the window is open. Copy, paste, closing the window and every shortcut go through them, so
/// without this menu they would do nothing.
@MainActor
enum MainMenu {
    /// The actions without a class of AppKit's own behind them. The app's delegate, last in the responder chain, has them.
    @MainActor @objc protocol Actions {
        func showAbout(_ sender: Any?)
        func showSettings(_ sender: Any?)
        func showPage(_ sender: NSMenuItem)
        func toggleSidebarFromMenu(_ sender: Any?)
        func openHelp(_ sender: Any?)
        func reportIssue(_ sender: Any?)
    }

    static func install(pages: [WindowSection]) {
        let main = NSMenu()
        main.addItem(holder("Gliese", [
            item(String(localized: "About Gliese"), #selector(Actions.showAbout)),
            .separator(),
            item(String(localized: "Settings…"), #selector(Actions.showSettings), ","),
            .separator(),
            item(String(localized: "Hide Gliese"), #selector(NSApplication.hide), "h"),
            item(String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications), "h", [.command, .option]),
            item(String(localized: "Show All"), #selector(NSApplication.unhideAllApplications)),
            .separator(),
            item(String(localized: "Quit Gliese"), #selector(NSApplication.terminate), "q")
        ]))
        main.addItem(holder(String(localized: "Edit"), [
            item(String(localized: "Undo"), Selector(("undo:")), "z"),
            item(String(localized: "Redo"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(String(localized: "Cut"), #selector(NSText.cut), "x"),
            item(String(localized: "Copy"), #selector(NSText.copy), "c"),
            item(String(localized: "Paste"), #selector(NSText.paste), "v"),
            item(String(localized: "Select All"), #selector(NSText.selectAll), "a")
        ]))
        main.addItem(holder(String(localized: "View"), pages.enumerated().map { index, page in
            let entry = item(page.title, #selector(Actions.showPage), index < 9 ? "\(index + 1)" : "")
            entry.representedObject = page.rawValue
            return entry
        } + [
            .separator(),
            item(String(localized: "Toggle Sidebar"), #selector(Actions.toggleSidebarFromMenu), "s", [.control, .command])
        ]))
        let window = holder(String(localized: "Window"), [
            item(String(localized: "Close"), #selector(NSWindow.performClose), "w"),
            item(String(localized: "Minimize"), #selector(NSWindow.performMiniaturize), "m"),
            item(String(localized: "Zoom"), #selector(NSWindow.performZoom))
        ])
        main.addItem(window)
        let help = holder(String(localized: "Help"), [
            item(String(localized: "Gliese Help"), #selector(Actions.openHelp), "?"),
            item(String(localized: "Report a Problem…"), #selector(Actions.reportIssue))
        ])
        main.addItem(help)
        NSApp.mainMenu = main
        // Tells macOS which menus are which, so it adds window tiling to one and the search field to the other.
        NSApp.windowsMenu = window.submenu
        NSApp.helpMenu = help.submenu
    }

    private static func holder(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        items.forEach(submenu.addItem)
        holder.submenu = submenu
        return holder
    }

    private static func item(
        _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
