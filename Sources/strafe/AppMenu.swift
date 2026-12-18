import AppKit

/// The app's main menu. strafe is an accessory app with no visible menu bar
/// until its Settings window is in front, but AppKit still routes key
/// equivalents through `NSApp.mainMenu`. Standard window shortcuts work only
/// when a menu item carries them, so this menu provides them.
@MainActor
enum AppMenu {
    static func make(settingsTarget: AnyObject) -> NSMenu {
        let mainMenu = NSMenu()

        let app = NSMenu()
        let settings = NSMenuItem(title: "Settings…", action: #selector(StatusItemController.showSettings), keyEquivalent: ",")
        settings.target = settingsTarget
        app.addItem(settings)
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Hide strafe", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Quit strafe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        mainMenu.addItem(submenuItem(app))

        // Closing the Settings window leaves strafe running in the background.
        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        mainMenu.addItem(submenuItem(window))
        NSApp.windowsMenu = window

        return mainMenu
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
