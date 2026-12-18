import CoreGraphics
import Foundation

@MainActor
protocol ArrowBindings: AnyObject {
    var registrationError: String? { get }
    func register(_ desired: [ShortcutAction: KeyboardShortcut])
    func unregister()
}

extension CarbonShortcuts: ArrowBindings {}

/// Opt-in acceleration for the native pair, adapted from eriko13's #14.
/// Only a passive flagsChanged tap and two exact Carbon activations are used.
/// Never subscribe to key-down or key-up, even briefly during registration.
@MainActor
final class ControlArrowInterceptor: ControlArrowHandling {
    private let engine: SwitchEngine
    private let shortcuts: SystemSpaceShortcuts
    private let accessibilityGranted: () -> Bool
    private let useNative: () -> Bool
    private let currentFlags: () -> CGEventFlags
    private let makeTap: (CGEventTapCallBack, UnsafeMutableRawPointer) -> (any EventTapHandle)?
    private var eventTap: (any EventTapHandle)?
    private var recoveryTimer: Timer?
    private var enabled = false
    private var suspended = false
    private var failure: String?
    private lazy var bindings: any ArrowBindings = CarbonShortcuts(signature: 0x53545246) { [weak self] in
        self?.handleHotKey($0)
    }

    init(engine: SwitchEngine, useNative: @escaping () -> Bool,
         shortcuts: SystemSpaceShortcuts = SystemSpaceShortcuts(),
         bindings: (any ArrowBindings)? = nil,
         accessibilityGranted: @escaping () -> Bool = { Permissions.isAccessibilityGranted },
         currentFlags: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) },
         makeTap: @escaping (CGEventTapCallBack, UnsafeMutableRawPointer) -> (any EventTapHandle)? = SystemEventTap.modifiers) {
        self.engine = engine
        self.shortcuts = shortcuts
        self.useNative = useNative
        self.accessibilityGranted = accessibilityGranted
        self.currentFlags = currentFlags
        self.makeTap = makeTap
        if let bindings { self.bindings = bindings }
    }

    isolated deinit {
        recoveryTimer?.invalidate()
        stopObserving()
    }

    var statusMessage: String? {
        if !suspended && shortcuts.needsRestore {
            return "Retrying restoration of the macOS Space shortcuts. Relaunch strafe if needed."
        }
        guard enabled else { return nil }
        guard accessibilityGranted() else { return "Allow Accessibility to use Control + ← / →." }
        guard eventTap?.isEnabled == true else { return "Waiting for modifier access. Retrying automatically." }
        if !suspended && !shortcuts.available {
            return "Requires both macOS Move left/right a space shortcuts on their default keys."
        }
        return failure
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        failure = nil
        recoverIfNeeded()
        if (enabled || shortcuts.needsRestore) && recoveryTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.recoverIfNeeded() }
            }
            RunLoop.main.add(timer, forMode: .common)
            recoveryTimer = timer
        }
    }

    func recoverIfNeeded() {
        guard enabled, accessibilityGranted() else {
            stopObserving()
            if !enabled && !shortcuts.needsRestore {
                recoveryTimer?.invalidate()
                recoveryTimer = nil
            }
            return
        }

        if eventTap?.isEnabled == true {
            // A missed Control release must not leave the native pair paused.
            if suspended {
                if !Self.controlAlone(currentFlags()) { resume() }
            } else {
                shortcuts.resume() // Retry an incomplete restoration.
            }
            return
        }
        stopObserving() // Also repairs a previous interrupted run.
        eventTap = makeTap({ _, type, event, context in
            if let context {
                let owner = Unmanaged<ControlArrowInterceptor>.fromOpaque(context).takeUnretainedValue()
                let flags: CGEventFlags = type == .flagsChanged ? event.flags : []
                MainActor.assumeIsolated { owner.handleTap(type: type, flags: flags) }
            }
            return Unmanaged.passUnretained(event)
        }, Unmanaged.passUnretained(self).toOpaque())
        eventTap?.enable()
        if eventTap?.isEnabled == true { handleModifiers(currentFlags()) }
    }

    private func stopObserving() {
        eventTap?.invalidate()
        eventTap = nil
        resume()
    }

    func handleTap(type: CGEventType, flags: CGEventFlags) {
        guard enabled else { return }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            resume()
            if accessibilityGranted() { eventTap?.enable() }
            if eventTap?.isEnabled == true && accessibilityGranted() {
                handleModifiers(currentFlags())
            } else {
                recoverIfNeeded()
            }
        case .flagsChanged:
            guard eventTap?.isEnabled == true else { resume(); return }
            handleModifiers(flags)
        default:
            break
        }
    }

    private static func controlAlone(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskControl) &&
            flags.isDisjoint(with: [.maskCommand, .maskShift, .maskAlternate, .maskSecondaryFn])
    }

    private func handleModifiers(_ flags: CGEventFlags) {
        guard Self.controlAlone(flags), accessibilityGranted(), !useNative() else {
            resume()
            return
        }
        guard !suspended, shortcuts.available else { return }
        // Never take away the native pair unless both Carbon registrations work.
        bindings.register([.left: .controlArrow(.left), .right: .controlArrow(.right)])
        if bindings.registrationError != nil {
            failure = "Could not register Control + ← / →. The macOS shortcuts are unchanged."
            bindings.unregister()
            return
        }
        suspended = shortcuts.suspend()
        if suspended {
            failure = nil
        } else {
            bindings.unregister()
            failure = "Could not pause the macOS Space shortcuts."
        }
    }

    private func resume() {
        if suspended { bindings.unregister() }
        suspended = false
        shortcuts.resume()
    }

    func handleHotKey(_ direction: SwitchDirection) {
        guard suspended else { return }
        guard accessibilityGranted(), !useNative() else {
            resume()
            return
        }
        do {
            try engine.switchSpace(direction)
        } catch SwitchEngineError.atEdge {
            return
        } catch {
            resume()
            failure = "Could not switch Spaces. The macOS shortcuts have been restored."
        }
    }
}
