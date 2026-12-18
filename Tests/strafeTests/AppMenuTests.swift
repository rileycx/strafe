import AppKit
import XCTest
@testable import strafe

/// AppKit routes Cmd+W, Cmd+M and Cmd+H only through main-menu items, so the
/// Settings window ignores those shortcuts unless the menu carries them.
@MainActor
final class AppMenuTests: XCTestCase {
    func testStandardShortcutsReachTheirAppKitActions() {
        _ = NSApplication.shared
        let menu = AppMenu.make(settingsTarget: NSObject())
        let expected: [String: Selector] = [
            "w": #selector(NSWindow.performClose(_:)),
            "m": #selector(NSWindow.performMiniaturize(_:)),
            "h": #selector(NSApplication.hide(_:)),
            "q": #selector(NSApplication.terminate(_:)),
            ",": #selector(StatusItemController.showSettings),
        ]
        for (key, action) in expected {
            let item = commandItem(key, in: menu)
            XCTAssertEqual(item?.action, action, "Cmd+\(key)")
        }
    }

    private func commandItem(_ key: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.keyEquivalent == key, item.keyEquivalentModifierMask == .command { return item }
            if let submenu = item.submenu, let match = commandItem(key, in: submenu) { return match }
        }
        return nil
    }
}
