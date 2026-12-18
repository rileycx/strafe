import CoreGraphics
import CStrafe
import XCTest
@testable import strafe

/// Adapted from #14. The tap, registered keys, WindowServer and switch engine
/// are all fakes. Each test has a separate disposable preferences suite.
@MainActor
final class ControlArrowTests: XCTestCase {
    private final class Engine: SwitchEngine {
        var directions: [SwitchDirection] = []
        var error: SwitchEngineError?
        func switchSpace(_ direction: SwitchDirection) throws {
            if let error { throw error }
            directions.append(direction)
        }
    }

    private final class Tap: EventTapHandle {
        var isEnabled = false
        var invalidated = false
        func enable() { if !invalidated { isEnabled = true } }
        func disable() { isEnabled = false }
        func invalidate() { disable(); invalidated = true }
    }

    private final class Bindings: ArrowBindings {
        var registrationError: String?
        var registered = false
        var attempts = 0
        func register(_ desired: [ShortcutAction: KeyboardShortcut]) {
            XCTAssertEqual(desired, [.left: .controlArrow(.left), .right: .controlArrow(.right)])
            attempts += 1
            registered = registrationError == nil
        }
        func unregister() { registered = false }
    }

    @MainActor
    private final class Session {
        let engine = Engine()
        let bindings = Bindings()
        var flags: CGEventFlags = []
        var granted = true
        var overlay = false
        var canCreate = true
        var taps: [Tap] = []
        var states = [StrafeShortcutEnabled, StrafeShortcutEnabled]
        var failWrites: Set<String> = []
        var writes: [String] = []
        let domain = "com.rileycx.strafe.tests." + UUID().uuidString
        lazy var store = UserDefaults(suiteName: domain)!

        isolated deinit { store.removePersistentDomain(forName: domain) }

        func shortcuts() -> SystemSpaceShortcuts {
            SystemSpaceShortcuts(store: store, state: { direction in
                self.states[direction == StrafeDirectionLeft ? 0 : 1]
            }, setEnabled: { direction, enabled in
                let index = direction == StrafeDirectionLeft ? 0 : 1
                let action = (index == 0 ? "L" : "R") + (enabled ? "+" : "-")
                self.writes.append(action)
                guard !self.failWrites.contains(action) else { return false }
                self.states[index] = enabled ? StrafeShortcutEnabled : StrafeShortcutDisabled
                return true
            })
        }

        func make() -> ControlArrowInterceptor {
            ControlArrowInterceptor(engine: engine, useNative: { self.overlay },
                                    shortcuts: shortcuts(), bindings: bindings,
                                    accessibilityGranted: { self.granted }, currentFlags: { self.flags },
                                    makeTap: { _, _ in
                guard self.canCreate else { return nil }
                let tap = Tap()
                self.taps.append(tap)
                return tap
            })
        }
    }

    func testPassiveMaskAndDefaultOff() {
        XCTAssertEqual(SystemEventTap.modifierMask, 1 << CGEventType.flagsChanged.rawValue)
        let s = Session()
        let arrows = s.make()
        arrows.setEnabled(false)
        arrows.handleTap(type: .flagsChanged, flags: .maskControl)
        arrows.handleHotKey(.left)
        XCTAssertTrue(s.writes.isEmpty && s.taps.isEmpty && s.engine.directions.isEmpty)
        XCTAssertEqual(s.bindings.attempts, 0)
    }

    func testOnlyControlArmsBothArrowsAndExtraModifiersRestoreNativeHandling() {
        let s = Session()
        let arrows = s.make()
        arrows.setEnabled(true)
        arrows.setEnabled(true)
        XCTAssertEqual(s.taps.count, 1)
        arrows.handleTap(type: .keyDown, flags: .maskControl)
        for flags: CGEventFlags in [.maskCommand, .maskShift, .maskAlternate, .maskSecondaryFn] {
            arrows.handleTap(type: .flagsChanged, flags: flags)
            arrows.handleTap(type: .flagsChanged, flags: flags.union(.maskControl))
        }
        XCTAssertTrue(s.writes.isEmpty)
        arrows.handleTap(type: .flagsChanged, flags: .maskControl)
        arrows.handleTap(type: .flagsChanged, flags: [.maskControl, .maskAlphaShift])
        XCTAssertTrue(s.bindings.registered)
        XCTAssertEqual(s.bindings.attempts, 1)
        XCTAssertEqual(s.writes, ["L-", "R-"])
        arrows.handleHotKey(.left)
        arrows.handleHotKey(.right)
        arrows.handleTap(type: .flagsChanged, flags: [.maskControl, .maskAlternate])
        arrows.handleTap(type: .flagsChanged, flags: [])
        arrows.handleHotKey(.right)
        XCTAssertTrue(s.engine.directions == [.left, .right])
        XCTAssertFalse(s.bindings.registered)
        XCTAssertEqual(s.writes, ["L-", "R-", "L+", "R+"])
    }

    func testDisabledRemappedOrUnavailableShortcutsAreNeverEnabled() {
        for state in [StrafeShortcutDisabled, StrafeShortcutRemapped, StrafeShortcutUnavailable] {
            let s = Session()
            s.states[1] = state
            s.flags = .maskControl
            let arrows = s.make()
            arrows.setEnabled(true)
            XCTAssertNotNil(arrows.statusMessage)
            arrows.setEnabled(false)
            XCTAssertTrue(s.writes.isEmpty)
            XCTAssertEqual(s.bindings.attempts, 0)
        }
    }

    func testPermissionTapAndRegistrationFailuresLeaveNativePairUntouched() {
        let s = Session()
        s.granted = false
        s.flags = .maskControl
        let arrows = s.make()
        arrows.setEnabled(true)
        XCTAssertNotNil(arrows.statusMessage)
        s.granted = true
        s.canCreate = false
        arrows.recoverIfNeeded()
        XCTAssertTrue(s.taps.isEmpty)
        s.canCreate = true
        s.bindings.registrationError = "busy"
        arrows.recoverIfNeeded()
        XCTAssertNotNil(arrows.statusMessage)
        XCTAssertFalse(s.bindings.registered)
        XCTAssertTrue(s.writes.isEmpty)
        s.bindings.registrationError = nil
        arrows.handleTap(type: .flagsChanged, flags: .maskControl)
        XCTAssertTrue(s.bindings.registered)
        s.granted = false
        arrows.handleHotKey(.left)
        arrows.recoverIfNeeded()
        XCTAssertTrue(s.taps[0].invalidated)
        XCTAssertFalse(s.bindings.registered)
        XCTAssertTrue(s.engine.directions.isEmpty)
        XCTAssertEqual(s.writes, ["L-", "R-", "L+", "R+"])
    }

    func testMissionControlAndGracePeriodKeepNativeHandling() {
        let s = Session()
        s.flags = .maskControl
        s.overlay = true
        let arrows = s.make()
        arrows.setEnabled(true)
        XCTAssertTrue(s.writes.isEmpty)
        s.overlay = false
        arrows.handleTap(type: .flagsChanged, flags: .maskControl)
        s.overlay = true
        arrows.handleHotKey(.right)
        XCTAssertTrue(s.engine.directions.isEmpty)
        XCTAssertFalse(s.bindings.registered)
        XCTAssertEqual(s.writes, ["L-", "R-", "L+", "R+"])
    }

    func testEdgeDoesNotDisarmButPostFailureRestoresBothKeys() {
        let s = Session()
        s.flags = .maskControl
        let arrows = s.make()
        arrows.setEnabled(true)
        s.engine.error = .atEdge
        arrows.handleHotKey(.left)
        XCTAssertTrue(s.bindings.registered)
        s.engine.error = .postFailed
        arrows.handleHotKey(.right)
        XCTAssertFalse(s.bindings.registered)
        XCTAssertTrue(s.engine.directions.isEmpty)
        XCTAssertNotNil(arrows.statusMessage)
    }

    func testTimeoutResyncsModifiersAndMissedControlUpIsRepaired() {
        for type: CGEventType in [.tapDisabledByTimeout, .tapDisabledByUserInput] {
            let s = Session()
            s.flags = .maskControl
            let arrows = s.make()
            arrows.setEnabled(true)
            s.taps[0].disable()
            arrows.handleTap(type: type, flags: [])
            XCTAssertEqual(s.writes, ["L-", "R-", "L+", "R+", "L-", "R-"])
            s.flags = []
            arrows.recoverIfNeeded()
            XCTAssertFalse(s.bindings.registered)
            XCTAssertEqual(s.states, [StrafeShortcutEnabled, StrafeShortcutEnabled])
            s.taps[0].invalidate()
            arrows.recoverIfNeeded()
            XCTAssertEqual(s.taps.count, 2)
            XCTAssertTrue(s.taps[1].isEnabled)
            arrows.setEnabled(false)
            arrows.handleTap(type: type, flags: .maskControl)
            XCTAssertTrue(s.taps[1].invalidated)
            XCTAssertEqual(s.taps.count, 2)
        }
    }

    func testPartialSuspendRollsBackAndUnregisters() {
        let s = Session()
        s.flags = .maskControl
        s.failWrites = ["R-"]
        let arrows = s.make()
        arrows.setEnabled(true)
        XCTAssertEqual(s.writes, ["L-", "R-", "L+"])
        XCTAssertFalse(s.bindings.registered)
        XCTAssertFalse(s.shortcuts().needsRestore)
    }

    func testCrashRecoveryEvenWithOptionOffRetriesOnlyFailedDirection() {
        let s = Session()
        XCTAssertTrue(s.shortcuts().suspend()) // Simulate a process disappearing.
        s.granted = false
        s.failWrites = ["R+"]
        let arrows = s.make()
        arrows.setEnabled(false)
        XCTAssertEqual(s.writes, ["L-", "R-", "L+", "R+"])
        XCTAssertTrue(s.shortcuts().needsRestore)
        XCTAssertNotNil(arrows.statusMessage)
        s.failWrites = []
        arrows.recoverIfNeeded()
        arrows.recoverIfNeeded()
        XCTAssertEqual(s.writes, ["L-", "R-", "L+", "R+", "R+"])
        XCTAssertFalse(s.shortcuts().needsRestore)
        XCTAssertTrue(s.taps.isEmpty)
        XCTAssertNil(arrows.statusMessage)
    }

    func testRecoveryLeavesSubsequentlyRemappedKeysAlone() {
        let s = Session()
        XCTAssertTrue(s.shortcuts().suspend())
        s.states[0] = StrafeShortcutRemapped
        s.states[1] = StrafeShortcutUnavailable
        let shortcuts = s.shortcuts()
        shortcuts.resume()
        XCTAssertTrue(shortcuts.needsRestore)
        XCTAssertEqual(s.writes, ["L-", "R-"])
        s.states[1] = StrafeShortcutDisabled
        shortcuts.resume()
        XCTAssertFalse(s.shortcuts().needsRestore)
        XCTAssertEqual(s.writes, ["L-", "R-", "R+"])
    }

    func testDisableWhileHeldRestoresOnceAndReenableResyncs() {
        let s = Session()
        s.flags = .maskControl
        let arrows = s.make()
        arrows.setEnabled(true)
        arrows.setEnabled(false)
        arrows.setEnabled(false)
        XCTAssertEqual(s.writes, ["L-", "R-", "L+", "R+"])
        XCTAssertFalse(s.bindings.registered)
        XCTAssertTrue(s.taps[0].invalidated)
        arrows.setEnabled(true)
        XCTAssertTrue(s.bindings.registered)
        arrows.handleTap(type: .flagsChanged, flags: [])
        XCTAssertFalse(s.bindings.registered)
        XCTAssertFalse(s.shortcuts().needsRestore)
    }
}
