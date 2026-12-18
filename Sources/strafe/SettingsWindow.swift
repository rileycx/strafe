import AppKit

/// Captures keys only as the first responder of strafe's visible settings window.
/// No global monitor (or keyboard event tap) is installed.
@MainActor
private final class ShortcutRecorder: NSButton {
    var recording = false
    var onRecord: ((NSEvent) -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onCancel?()
        } else if !event.isARepeat {
            onRecord?(event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let hotkeys: HotkeyManager
    private let engine: GestureSwitchEngine?
    private let interceptor: SwipeInterceptor
    private var recorders: [ShortcutAction: ShortcutRecorder] = [:]
    private var recordingAction: ShortcutAction?
    private let enableShortcuts = NSButton(checkboxWithTitle: "Enable custom shortcuts", target: nil, action: nil)
    private let speed = NSPopUpButton(frame: .zero, pullsDown: false)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let controlArrows = NSButton(checkboxWithTitle: "Use strafe for Control + ← / →", target: nil, action: nil)
    private let controlHelp = NSTextField(wrappingLabelWithString: "")
    private let swipeStatus = NSTextField(wrappingLabelWithString: "")
    private let followFinger = NSButton(checkboxWithTitle: "Follow finger while swiping", target: nil, action: nil)
    private let release = NSPopUpButton(frame: .zero, pullsDown: false)
    private let flickSensitivity = NSSlider(value: Double(FollowFinger.defaultFlickSensitivity),
        minValue: Double(FollowFinger.flickSensitivityRange.lowerBound),
        maxValue: Double(FollowFinger.flickSensitivityRange.upperBound), target: nil, action: nil)
    private let flickValue = NSTextField(labelWithString: "")
    private var statusTimer: Timer?

    init(hotkeys: HotkeyManager, engine: GestureSwitchEngine?, interceptor: SwipeInterceptor) {
        self.hotkeys = hotkeys
        self.engine = engine
        self.interceptor = interceptor
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "strafe Settings"
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("strafe.settings")
        super.init(window: window)
        window.delegate = self
        window.center()
        buildContent()
        hotkeys.onStateChanged = { [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func showSettings() {
        refresh()
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStatus() }
        }
    }

    private func buildContent() {
        guard let content = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24)
        ])

        let heading = NSTextField(labelWithString: "Keyboard shortcuts")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        stack.addArrangedSubview(heading)
        enableShortcuts.target = self
        enableShortcuts.action = #selector(toggleShortcuts)
        stack.addArrangedSubview(enableShortcuts)

        for action in ShortcutAction.allCases {
            let label = NSTextField(labelWithString: action.title)
            label.widthAnchor.constraint(equalToConstant: 135).isActive = true
            let recorder = ShortcutRecorder(title: "", target: self, action: #selector(beginRecording(_:)))
            recorder.bezelStyle = .rounded
            recorder.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            recorder.widthAnchor.constraint(equalToConstant: 210).isActive = true
            recorder.setAccessibilityLabel("\(action.title) shortcut")
            recorder.onRecord = { [weak self] event in self?.record(event, for: action) }
            recorder.onCancel = { [weak self] in self?.cancelRecording() }
            recorders[action] = recorder
            let clear = NSButton(title: "Clear", target: self, action: #selector(clearShortcut(_:)))
            clear.bezelStyle = .rounded
            clear.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            let row = NSStackView(views: [label, recorder, clear])
            row.spacing = 10
            stack.addArrangedSubview(row)
        }
        let help = NSTextField(wrappingLabelWithString: "Click a shortcut, then press a key with ⌘, ⌃, or ⌥ (or a function key). Press Esc to cancel. Changes apply immediately.")
        help.textColor = .secondaryLabelColor
        help.font = .systemFont(ofSize: 12)
        stack.addArrangedSubview(help)
        help.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let reset = NSButton(title: "Restore Default Shortcuts", target: self, action: #selector(restoreDefaults))
        reset.bezelStyle = .rounded
        stack.addArrangedSubview(reset)

        message.font = .systemFont(ofSize: 12)
        message.textColor = .systemRed
        stack.addArrangedSubview(message)
        message.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        message.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true

        controlArrows.target = self
        controlArrows.action = #selector(toggleControlArrows)
        controlArrows.setAccessibilityLabel("Use strafe for Control + Left and Right Arrow")
        stack.addArrangedSubview(controlArrows)
        controlHelp.font = .systemFont(ofSize: 12)
        stack.addArrangedSubview(controlHelp)
        controlHelp.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        controlHelp.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true

        let divider = NSBox()
        divider.boxType = .separator
        stack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let transitions = NSTextField(labelWithString: "Space transitions")
        transitions.font = .systemFont(ofSize: 16, weight: .semibold)
        stack.addArrangedSubview(transitions)
        speed.addItems(withTitles: TransitionSpeed.allCases.map(\.title))
        speed.target = self
        speed.action = #selector(changeSpeed)
        speed.isEnabled = engine != nil
        speed.setAccessibilityLabel("Transition speed for swipes and keyboard shortcuts")
        stack.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: "Transition speed"), speed]))
        let speedHelp = NSTextField(wrappingLabelWithString: "Applies to keyboard shortcuts, and to trackpad swipes unless Follow finger is on.")
        speedHelp.font = .systemFont(ofSize: 12)
        speedHelp.textColor = .secondaryLabelColor
        stack.addArrangedSubview(speedHelp)
        speedHelp.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let gestureDivider = NSBox()
        gestureDivider.boxType = .separator
        stack.addArrangedSubview(gestureDivider)
        gestureDivider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let gestures = NSTextField(labelWithString: "Trackpad gestures")
        gestures.font = .systemFont(ofSize: 16, weight: .semibold)
        stack.addArrangedSubview(gestures)
        followFinger.target = self
        followFinger.action = #selector(toggleFollow)
        stack.addArrangedSubview(followFinger)
        let followHelp = NSTextField(wrappingLabelWithString: "Flick or drag halfway to switch. A higher sensitivity makes lighter flicks count.")
        followHelp.font = .systemFont(ofSize: 12)
        followHelp.textColor = .secondaryLabelColor
        stack.addArrangedSubview(followHelp)
        followHelp.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        release.addItems(withTitles: ReleaseSpeed.allCases.map(\.title))
        release.target = self
        release.action = #selector(changeRelease)
        release.setAccessibilityLabel("Release speed for follow-finger swipes")
        stack.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: "Release speed"), release]))
        let flickLabel = NSTextField(labelWithString: "Flick sensitivity")
        flickSensitivity.target = self
        flickSensitivity.action = #selector(changeFlickSensitivity)
        flickSensitivity.setAccessibilityLabel(flickLabel.stringValue)
        flickValue.alignment = .right
        flickValue.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let flickRow = NSStackView(views: [flickLabel, flickSensitivity, flickValue])
        flickRow.spacing = 8
        stack.addArrangedSubview(flickRow)
        flickRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        swipeStatus.font = .systemFont(ofSize: 12)
        swipeStatus.textColor = .secondaryLabelColor
        stack.addArrangedSubview(swipeStatus)
        swipeStatus.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24).isActive = true
        window?.setContentSize(NSSize(width: 550, height: 640))
    }

    private func refresh() {
        enableShortcuts.state = HotkeyManager.enabled ? .on : .off
        controlArrows.state = HotkeyManager.controlArrowsEnabled ? .on : .off
        for action in ShortcutAction.allCases {
            let recorder = recorders[action]!
            recorder.recording = recordingAction == action
            recorder.title = recorder.recording ? "Type shortcut… (Esc cancels)" : (action.storedShortcut?.displayName ?? "Record Shortcut…")
        }
        if let error = hotkeys.registrationError { message.stringValue = error }
        refreshMotion()
        refreshStatus()
    }

    func refreshMotion() {
        speed.selectItem(at: (engine?.transitionSpeed ?? TransitionSpeed.stored).rawValue)
        followFinger.state = FollowFinger.enabled ? .on : .off
        release.selectItem(at: ReleaseSpeed.stored.rawValue)
        release.isEnabled = FollowFinger.enabled
        flickSensitivity.isEnabled = FollowFinger.enabled
        flickSensitivity.integerValue = FollowFinger.flickSensitivity
        flickValue.stringValue = "\(flickSensitivity.integerValue)%"
    }

    private func refreshStatus() {
        swipeStatus.stringValue = interceptor.statusDescription
        let warning = hotkeys.controlArrowStatus
        controlHelp.textColor = warning == nil ? .secondaryLabelColor : .systemOrange
        controlHelp.stringValue = warning ?? "While Control is held, strafe pauses the two macOS Space shortcuts. If strafe quits unexpectedly, reopen it to restore them."
    }

    @objc private func beginRecording(_ sender: NSButton) {
        guard let value = sender.identifier?.rawValue, let action = ShortcutAction(rawValue: value) else { return }
        recordingAction = action
        message.stringValue = ""
        hotkeys.setRecording(true)
        refresh()
        window?.makeFirstResponder(sender)
    }

    private func record(_ event: NSEvent, for action: ShortcutAction) {
        let shortcut = KeyboardShortcut(event: event)
        if let error = shortcut.validationError {
            message.stringValue = error
            return
        }
        recordingAction = nil
        let error = hotkeys.updateShortcut(shortcut, for: action)
        // Duplicate validation happens before updateShortcut resumes registration.
        hotkeys.setRecording(false)
        refresh()
        message.stringValue = error ?? ""
    }

    private func cancelRecording() {
        recordingAction = nil
        hotkeys.setRecording(false)
        refresh()
    }

    @objc private func clearShortcut(_ sender: NSButton) {
        guard let value = sender.identifier?.rawValue, let action = ShortcutAction(rawValue: value) else { return }
        cancelRecording()
        let error = hotkeys.updateShortcut(nil, for: action)
        refresh()
        message.stringValue = error ?? ""
    }

    @objc private func restoreDefaults() {
        cancelRecording()
        let error = hotkeys.restoreDefaultShortcuts()
        refresh()
        message.stringValue = error ?? ""
    }

    @objc private func toggleShortcuts() {
        let enabled = enableShortcuts.state == .on
        cancelRecording()
        HotkeyManager.persist(enabled: enabled)
        hotkeys.applyStoredState()
        message.stringValue = hotkeys.registrationError ?? ""
        refresh()
    }

    @objc private func toggleControlArrows() {
        let enabled = controlArrows.state == .on
        cancelRecording()
        HotkeyManager.persistControlArrows(enabled: enabled)
        hotkeys.applyStoredState()
    }

    @objc private func toggleFollow() {
        FollowFinger.persist(enabled: followFinger.state == .on)
        refresh()
    }

    @objc private func changeFlickSensitivity() {
        FollowFinger.flickSensitivity = flickSensitivity.integerValue
        flickValue.stringValue = "\(FollowFinger.flickSensitivity)%"
    }

    @objc private func changeRelease() {
        ReleaseSpeed(rawValue: release.indexOfSelectedItem)?.persist()
    }

    @objc private func changeSpeed() {
        let selected = TransitionSpeed.from(rawValue: speed.indexOfSelectedItem)
        selected.persist()
        engine?.setTransitionSpeed(selected)
    }

    func windowDidResignKey(_ notification: Notification) { cancelRecording() }
    func windowWillClose(_ notification: Notification) {
        cancelRecording()
        statusTimer?.invalidate()
        statusTimer = nil
    }
}
