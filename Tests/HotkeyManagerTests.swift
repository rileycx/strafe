import AppKit
import Carbon.HIToolbox

// Compile the production manager with an isolated preferences domain and
// replacement Carbon registration functions. No real shortcuts are captured.
enum Preferences {
    static let domain = CommandLine.arguments[1]
    nonisolated(unsafe) static let store = UserDefaults(suiteName: domain)!
}
enum SwitchDirection { case left, right }
protocol SwitchEngine { func switchSpace(_ direction: SwitchDirection) throws }
struct TestEngine: SwitchEngine {
    func switchSpace(_ direction: SwitchDirection) throws {
        preconditionFailure("No keyboard events should be delivered during these tests")
    }
}
@_silgen_name("test_active_hotkeys") private func activeHotkeys() -> UInt32
@_silgen_name("test_registration_count") private func registrationCount() -> UInt32
@_silgen_name("test_reject_key") private func rejectKey(_ key: UInt32)

@MainActor
private final class TestArrows: ControlArrowHandling {
    var statusMessage: String?
    var enabled = false
    func setEnabled(_ enabled: Bool) { self.enabled = enabled }
}

@main struct HotkeyManagerTests {
    @MainActor static func main() {
        let mode = CommandLine.arguments[2]
        if mode == "on" || mode == "off" {
            HotkeyManager.persist(enabled: mode == "on")
            return
        }
        if mode == "arrows-on" || mode == "arrows-off" {
            HotkeyManager.persistControlArrows(enabled: mode == "arrows-on")
            return
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let arrows = TestArrows()
        let manager = HotkeyManager(engine: TestEngine(), controlArrows: arrows)
        manager.start()
        defer { manager.stop() }
        if mode == "selftest" {
            precondition(!HotkeyManager.controlArrowsEnabled && !arrows.enabled)
            precondition(HotkeyManager.enabled && activeHotkeys() == 2)
            manager.start()
            manager.applyStoredState()
            manager.applyStoredState()
            precondition(activeHotkeys() == 2 && registrationCount() == 2)
            HotkeyManager.persist(enabled: false)
            manager.applyStoredState()
            precondition(activeHotkeys() == 0)
            manager.applyStoredState()
            precondition(activeHotkeys() == 0)
            HotkeyManager.persist(enabled: true)
            manager.applyStoredState()
            precondition(activeHotkeys() == 2 && registrationCount() == 4)
            manager.stop()
            precondition(activeHotkeys() == 0)
            manager.start()
            precondition(activeHotkeys() == 2)
            let custom = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | shiftKey))
            precondition(manager.updateShortcut(custom, for: .left) == nil)
            precondition(ShortcutAction.left.storedShortcut == custom && activeHotkeys() == 2)
            precondition(manager.updateShortcut(custom, for: .right) != nil)
            precondition(ShortcutAction.right.storedShortcut == ShortcutAction.right.defaultShortcut)
            precondition(manager.updateShortcut(KeyboardShortcut(keyCode: 0, modifiers: 0), for: .left) != nil)
            precondition(manager.updateShortcut(KeyboardShortcut(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(cmdKey)), for: .left) != nil)
            precondition(custom.displayName.hasPrefix("⇧⌘"))
            manager.setRecording(true)
            precondition(activeHotkeys() == 0)
            manager.setRecording(false)
            precondition(activeHotkeys() == 2)
            rejectKey(UInt32(kVK_ANSI_K))
            let conflicting = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey))
            precondition(manager.updateShortcut(conflicting, for: .left) != nil)
            precondition(ShortcutAction.left.storedShortcut == custom && activeHotkeys() == 2)
            precondition(manager.registrationError == nil)
            rejectKey(UInt32.max)
            precondition(manager.updateShortcut(nil, for: .right) == nil)
            precondition(ShortcutAction.right.storedShortcut == nil && activeHotkeys() == 1)
            manager.stop()
            manager.start()
            precondition(activeHotkeys() == 1 && ShortcutAction.left.storedShortcut == custom)
            precondition(manager.restoreDefaultShortcuts() == nil && activeHotkeys() == 2)
            precondition(ShortcutAction.left.storedShortcut == ShortcutAction.left.defaultShortcut)
            HotkeyManager.persistControlArrows(enabled: true)
            manager.applyStoredState()
            precondition(arrows.enabled && activeHotkeys() == 2)
            manager.setRecording(true)
            precondition(!arrows.enabled && activeHotkeys() == 0)
            manager.setRecording(false)
            precondition(arrows.enabled && activeHotkeys() == 2)
            precondition(manager.updateShortcut(.controlArrow(.left), for: .left) != nil)
            precondition(ShortcutAction.left.storedShortcut == ShortcutAction.left.defaultShortcut)
            HotkeyManager.persistControlArrows(enabled: false)
            manager.applyStoredState()
            precondition(manager.updateShortcut(.controlArrow(.left), for: .left) == nil)
            HotkeyManager.persistControlArrows(enabled: true)
            manager.applyStoredState()
            precondition(!arrows.enabled && manager.controlArrowStatus != nil && activeHotkeys() == 2)
            precondition(manager.restoreDefaultShortcuts() == nil)
            precondition(arrows.enabled && manager.controlArrowStatus == nil && activeHotkeys() == 2)
            manager.stop()
            precondition(!arrows.enabled && activeHotkeys() == 0)
            HotkeyManager.persistControlArrows(enabled: false)

            // Both pairs use the same numeric IDs. A foreign or stale Carbon
            // activation must never reach the other pair's handler.
            var fired: [SwitchDirection] = []
            let pair = CarbonShortcuts(signature: 42) { fired.append($0) }
            let shortcuts: [ShortcutAction: KeyboardShortcut] = [.left: .controlArrow(.left), .right: .controlArrow(.right)]
            rejectKey(UInt32(kVK_RightArrow))
            pair.register(shortcuts)
            precondition(pair.registrationError != nil && activeHotkeys() == 0)
            rejectKey(UInt32.max)
            pair.register(shortcuts)
            precondition(pair.registrationError == nil && activeHotkeys() == 2)
            precondition(pair.dispatch(EventHotKeyID(signature: 44, id: 1)) == eventNotHandledErr)
            precondition(pair.dispatch(EventHotKeyID(signature: 42, id: 5)) == eventNotHandledErr)
            precondition(pair.dispatch(EventHotKeyID(signature: 42, id: 1)) == noErr)
            precondition(pair.dispatch(EventHotKeyID(signature: 42, id: 2)) == noErr)
            pair.unregister()
            precondition(pair.dispatch(EventHotKeyID(signature: 42, id: 1)) == eventNotHandledErr)
            precondition(fired == [.left, .right] && activeHotkeys() == 0)
            print("PASS: independent opt-in, recording, conflicts, Carbon signatures, and partial registration rollback")
            print("PASS: default, repeated enable/disable, and restart")
            print("PASS: customization, persistence, duplicate/reserved validation, recorder suspension, conflict rollback, clear, restore")
            return
        }
        precondition(mode == "listen")
        func status() -> String { "\(activeHotkeys()) \(arrows.enabled ? "on" : "off")" }
        var previous = status()
        print("ACTIVE \(previous)"); fflush(stdout)
        let deadline = Date(timeIntervalSinceNow: 25)
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in }
        RunLoop.main.add(timer, forMode: .default)
        defer { timer.invalidate() }
        while Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            let current = status()
            if current != previous {
                print("ACTIVE \(current)"); fflush(stdout)
                previous = current
            }
        }
    }
}
