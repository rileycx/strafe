import Foundation
import CStrafe

/// The native pair takes precedence over registered Carbon hotkeys. Pause it
/// only if *both* directions are still enabled on the stock Control arrows.
/// All changes are live WindowServer calls, never system preference writes.
@MainActor
final class SystemSpaceShortcuts {
    private static let recoveryKey = "pendingSpaceShortcutRestore"
    private static let pair = [(1, StrafeDirectionLeft), (2, StrafeDirectionRight)]
    private let store: UserDefaults
    private let state: (StrafeDirection) -> StrafeShortcutState
    private let setEnabled: (StrafeDirection, Bool) -> Bool
    private var pending: Int

    init(store: UserDefaults = Preferences.store,
         state: @escaping (StrafeDirection) -> StrafeShortcutState = strafe_space_shortcut_state,
         setEnabled: @escaping (StrafeDirection, Bool) -> Bool = strafe_set_space_shortcut_enabled) {
        self.store = store
        self.state = state
        self.setEnabled = setEnabled
        pending = store.integer(forKey: Self.recoveryKey) & 3
    }

    var needsRestore: Bool { pending != 0 }

    var available: Bool {
        !needsRestore && Self.pair.allSatisfy { state($0.1) == StrafeShortcutEnabled }
    }

    func suspend() -> Bool {
        guard available else { return false }
        // Write the recovery marker *before* changing live state. A crash at
        // any point can be repaired on next launch, even with the option off.
        store.set(3, forKey: Self.recoveryKey)
        guard store.synchronize() else {
            store.removeObject(forKey: Self.recoveryKey)
            return false
        }
        pending = 3
        for (_, direction) in Self.pair {
            guard setEnabled(direction, false) else {
                resume()
                return false
            }
        }
        return true
    }

    func resume() {
        guard needsRestore else { return }
        let previous = pending
        for (bit, direction) in Self.pair where pending & bit != 0 {
            switch state(direction) {
            case StrafeShortcutEnabled, StrafeShortcutRemapped:
                // Already restored, or the user changed its mapping.
                break
            case StrafeShortcutDisabled:
                guard setEnabled(direction, true) else { continue }
            default:
                continue // Keep this bit for a later retry.
            }
            pending &= ~bit
        }
        guard pending != previous else { return }
        if needsRestore { store.set(pending, forKey: Self.recoveryKey) }
        else { store.removeObject(forKey: Self.recoveryKey) }
        store.synchronize()
    }
}
