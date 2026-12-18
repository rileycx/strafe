import Carbon.HIToolbox
import Foundation

/// Manages two independent features. Custom shortcuts default to
/// Control+Option+Left/Right and use Carbon alone. Taking over macOS's
/// Control+Left/Right is opt-in and requires a passive modifier observer.
@MainActor
final class HotkeyManager {
    private let bindings: CarbonShortcuts
    private let controlArrows: (any ControlArrowHandling)?
    private var settingsObserver: (any NSObjectProtocol)?
    var registrationError: String? { bindings.registrationError }
    private var isRecording = false
    var onStateChanged: (() -> Void)?

    nonisolated private static let settingsChanged = Notification.Name(
        "com.rileycx.strafe.hotkeysChanged"
    )

    init(engine: SwitchEngine, controlArrows: (any ControlArrowHandling)? = nil) {
        self.controlArrows = controlArrows
        bindings = CarbonShortcuts(signature: 0x534E4150) { direction in // 'SNAP'
            do {
                try engine.switchSpace(direction)
            } catch {
                FileHandle.standardError.write(
                    Data("[HotkeyManager] switchSpace failed: \(error)\n".utf8)
                )
            }
        }
    }

    func start() {
        guard settingsObserver == nil else { return }
        settingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.settingsChanged, object: Preferences.domain, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.settingsObserver != nil else { return }
                self.applyStoredState()
            }
        }
        applyStoredState()
    }

    func stop() {
        if let settingsObserver {
            DistributedNotificationCenter.default().removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        controlArrows?.setEnabled(false)
        bindings.unregister()
    }

    private var hasArrowConflict: Bool {
        Self.enabled && ShortcutAction.allCases.contains { $0.storedShortcut?.isControlArrow == true }
    }

    var controlArrowStatus: String? {
        if Self.controlArrowsEnabled && !isRecording && hasArrowConflict {
            return "Choose different custom shortcuts before enabling Control + ← / →."
        }
        return controlArrows?.statusMessage
    }

    /// Match both shortcut pairs to their persisted settings.
    func applyStoredState() {
        // Refresh the cache after another process changes the shared preference.
        Preferences.store.synchronize()
        let useArrows = Self.controlArrowsEnabled && !isRecording && !hasArrowConflict
        if !useArrows { controlArrows?.setEnabled(false) }
        if Self.enabled && !isRecording {
            bindings.register(Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.compactMap { action in
                action.storedShortcut.map { (action, $0) }
            }))
        } else {
            bindings.unregister()
        }
        if useArrows { controlArrows?.setEnabled(true) }
        onStateChanged?()
    }

    /// Suspend our Carbon registrations so the local recorder can see even an
    /// existing strafe shortcut. Also give the native shortcuts back to macOS.
    func setRecording(_ recording: Bool) {
        isRecording = recording
        applyStoredState()
    }

    /// Changes are transactional: a chord owned by another app is rejected and
    /// the previous setting/registrations are restored before returning.
    func updateShortcut(_ shortcut: KeyboardShortcut?, for action: ShortcutAction) -> String? {
        if let error = shortcut?.validationError { return error }
        if Self.controlArrowsEnabled, shortcut?.isControlArrow == true {
            return "Control + ← / → is already enabled. Choose a different shortcut."
        }
        let other: ShortcutAction = action == .left ? .right : .left
        if let shortcut, shortcut == other.storedShortcut {
            return "That shortcut is already assigned to \(other.title)."
        }
        let previous = action.storedShortcut
        action.persist(shortcut)
        isRecording = false
        applyStoredState()
        if let error = registrationError {
            action.persist(previous)
            applyStoredState()
            return error
        }
        Self.notifySettingsChanged()
        return nil
    }

    func restoreDefaultShortcuts() -> String? {
        let previous = ShortcutAction.allCases.map { ($0, $0.storedShortcut) }
        for action in ShortcutAction.allCases { action.persist(action.defaultShortcut) }
        isRecording = false
        applyStoredState()
        if let error = registrationError {
            for (action, shortcut) in previous { action.persist(shortcut) }
            applyStoredState()
            return error
        }
        Self.notifySettingsChanged()
        return nil
    }

    // MARK: - Persistence

    /// `nonisolated` so the CLI (`strafe hotkeys [on|off]`, no run loop, no
    /// main actor) can read/write this without hopping actors.

    nonisolated static let enabledStorageKey = "spaceHotkeysEnabled"

    /// The persisted setting. An absent key — a fresh install — means `true`,
    /// so strafe's out-of-the-box behaviour is unchanged by this feature.
    /// `object(forKey:)` rather than `bool(forKey:)` so "never set" is
    /// distinguishable from a stored `false`.
    nonisolated static var enabled: Bool {
        Preferences.store.object(forKey: enabledStorageKey) as? Bool ?? true
    }

    nonisolated static func persist(enabled: Bool) {
        Preferences.store.set(enabled, forKey: enabledStorageKey)
        notifySettingsChanged()
    }

    // Independent of the customizable pair, and always opt-in.
    nonisolated private static let controlArrowsKey = "controlArrowsEnabled"
    nonisolated static var controlArrowsEnabled: Bool { Preferences.store.bool(forKey: controlArrowsKey) }

    nonisolated static func persistControlArrows(enabled: Bool) {
        Preferences.store.set(enabled, forKey: controlArrowsKey)
        notifySettingsChanged()
    }

    nonisolated private static func notifySettingsChanged() {
        // Flush before notifying so a resident app cannot read the previous value.
        Preferences.store.synchronize()
        DistributedNotificationCenter.default().postNotificationName(
            settingsChanged, object: Preferences.domain, userInfo: nil, deliverImmediately: true
        )
    }
}

@MainActor
protocol ControlArrowHandling: AnyObject {
    var statusMessage: String? { get }
    func setEnabled(_ enabled: Bool)
}

/// Each pair owns its own signature. A Carbon callback must decline events
/// belonging to the other pair, even when the numeric action IDs coincide.
@MainActor
final class CarbonShortcuts {
    private let signature: OSType
    private let handle: (SwitchDirection) -> Void
    private var eventHandler: EventHandlerRef?
    private var leftHotKey: EventHotKeyRef?
    private var rightHotKey: EventHotKeyRef?
    private var registeredShortcuts: [ShortcutAction: KeyboardShortcut] = [:]
    private(set) var registrationError: String?
    private static let leftID: UInt32 = 1
    private static let rightID: UInt32 = 2

    init(signature: OSType, handle: @escaping (SwitchDirection) -> Void) {
        self.signature = signature
        self.handle = handle
    }

    isolated deinit { unregister() }

    /// Install the Carbon event handler and register both hotkeys.
    func register(_ desired: [ShortcutAction: KeyboardShortcut]) {
        if desired == registeredShortcuts, registrationError == nil { return }
        unregister()
        if let left = desired[.left], left == desired[.right] {
            registrationError = "Previous Space and Next Space must use different shortcuts."
            return
        }
        guard !desired.isEmpty else { return }
        guard installHandlerIfNeeded() else { return }
        if let shortcut = desired[.left] {
            leftHotKey = registerHotKey(shortcut: shortcut, action: .left, id: Self.leftID)
        }
        if registrationError == nil, let shortcut = desired[.right] {
            rightHotKey = registerHotKey(shortcut: shortcut, action: .right, id: Self.rightID)
        }
        if let error = registrationError {
            unregister()
            registrationError = error
        } else {
            registeredShortcuts = desired
        }
    }

    /// Unregister hotkeys and remove the handler.
    func unregister() {
        if let leftHotKey { UnregisterEventHotKey(leftHotKey) }
        if let rightHotKey { UnregisterEventHotKey(rightHotKey) }
        leftHotKey = nil
        rightHotKey = nil
        registeredShortcuts = [:]
        registrationError = nil
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    // MARK: - Internals

    private func installHandlerIfNeeded() -> Bool {
        guard eventHandler == nil else { return true }

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userInfo -> OSStatus in
                guard let userInfo, let event else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<CarbonShortcuts>.fromOpaque(userInfo).takeUnretainedValue()

                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }

                // Carbon calls back on the main thread; hop to the main actor.
                return MainActor.assumeIsolated { manager.dispatch(hotKeyID) }
            },
            1,
            &spec,
            userInfo,
            &eventHandler
        )
        if status != noErr {
            registrationError = "Could not install the shortcut handler (macOS error \(status))."
        }
        return status == noErr
    }

    private func registerHotKey(shortcut: KeyboardShortcut, action: ShortcutAction, id: UInt32) -> EventHotKeyRef? {
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, ref != nil else {
            registrationError = "\(action.title): \(shortcut.displayName) could not be registered (macOS error \(status)). It may be in use by another app or macOS. Choose another shortcut or release it there."
            FileHandle.standardError.write(
                Data("[HotkeyManager] RegisterEventHotKey failed (status \(status)) for id \(id)\n".utf8)
            )
            return nil
        }
        return ref
    }

    func dispatch(_ hotKeyID: EventHotKeyID) -> OSStatus {
        guard hotKeyID.signature == signature else { return OSStatus(eventNotHandledErr) }
        switch hotKeyID.id {
        case Self.leftID where leftHotKey != nil: handle(.left)
        case Self.rightID where rightHotKey != nil: handle(.right)
        default: return OSStatus(eventNotHandledErr)
        }
        return noErr
    }
}
