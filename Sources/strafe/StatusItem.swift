import AppKit

/// The menu-bar controller. Owns the `NSStatusItem` and wires its menu to the
/// interceptor / permission state. LSUIElement is set in the bundled
/// Info.plist so there is no dock icon.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let interceptor: SwipeInterceptor
    private let engine: GestureSwitchEngine?
    private let hotkeys: HotkeyManager?
    private var settings: SettingsWindowController?

    private let toggleItem = NSMenuItem(
        title: "Enable", action: #selector(toggleEnabled), keyEquivalent: ""
    )
    private let speedItem = NSMenuItem(
        title: "Transition speed", action: nil, keyEquivalent: ""
    )
    private var speedItems: [NSMenuItem] = []
    private let hotkeysItem = NSMenuItem(
        title: "Custom Space shortcuts", action: #selector(toggleHotkeys), keyEquivalent: ""
    )
    private let controlArrowsItem = NSMenuItem(
        title: "Use strafe for Control + ← / →", action: #selector(toggleControlArrows), keyEquivalent: ""
    )
    private let followItem = NSMenuItem(
        title: "Follow finger while swiping", action: #selector(toggleFollow), keyEquivalent: ""
    )
    private let releaseItem = NSMenuItem(title: "Release speed", action: nil, keyEquivalent: "")
    private var releaseItems: [NSMenuItem] = []
    private let accessibilityItem = NSMenuItem(
        title: "Accessibility granted: —", action: nil, keyEquivalent: ""
    )

    /// Shipped version, read from the bundle so `VERSION` stays the single
    /// source of truth (`Scripts/bundle.sh` stamps it into Info.plist). A bare
    /// `swift build` binary has no Info.plist, and "dev" is the honest answer
    /// there — it genuinely isn't a released build.
    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    init(interceptor: SwipeInterceptor, engine: GestureSwitchEngine? = nil, hotkeys: HotkeyManager? = nil) {
        self.interceptor = interceptor
        self.engine = engine
        self.hotkeys = hotkeys
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let hotkeys {
            settings = SettingsWindowController(hotkeys: hotkeys, engine: engine, interceptor: interceptor)
        }

        // AppKit restores the previous visibility; every new launch starts visible.
        statusItem.isVisible = true

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "rectangle.on.rectangle",
                accessibilityDescription: "strafe"
            )
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.delegate = self

        toggleItem.target = self
        accessibilityItem.isEnabled = false

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(reloadMotion(_:)), name: Preferences.motionChanged,
            object: Preferences.domain, suspensionBehavior: .deliverImmediately
        )
        engine?.setTransitionSpeed(TransitionSpeed.stored)

        menu.addItem(toggleItem)
        followItem.target = self
        menu.addItem(followItem)
        // Follow-finger release presets; shown only while that mode is on.
        releaseItems = addPresetSubmenu(ReleaseSpeed.self, to: releaseItem, action: #selector(selectRelease(_:)))
        menu.addItem(releaseItem)
        buildSpeedSubmenu(into: menu)
        if hotkeys != nil {
            hotkeysItem.target = self
            menu.addItem(hotkeysItem)
            controlArrowsItem.target = self
            controlArrowsItem.toolTip = "Pause the macOS Space shortcuts while Control is held. See Settings for details."
            menu.addItem(controlArrowsItem)
        }
        menu.addItem(accessibilityItem)
        if settings != nil {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
            item.target = self
            menu.addItem(item)
        }

        // Update story, stated rather than performed. strafe cannot reach the
        // internet, so it cannot check for a new version; instead of a
        // check-for-updates button that would need that ability, the menu just
        // says what's running and where newer builds live. Both items are inert
        // text — nothing is opened, copied, or fetched. Keeping them inert is
        // what lets the greps in SECURITY.md keep returning zero hits, so
        // resist the urge to make this line clickable.
        menu.addItem(.separator())
        for line in ["strafe \(Self.version)",
                     "No auto-update — github.com/rileycx/strafe"] {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let hide = NSMenuItem(
            title: "Hide from menu bar", action: #selector(hideFromMenuBar), keyEquivalent: ""
        )
        hide.target = self
        menu.addItem(hide)
        let quit = NSMenuItem(title: "Quit strafe", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
        refresh()
    }

    @objc private func reloadMotion(_ notification: Notification) {
        Preferences.store.synchronize()
        engine?.setTransitionSpeed(TransitionSpeed.stored)
        settings?.refreshMotion()
        refresh()
    }

    // Show the icon again. Called when the app is reopened while it is already running.
    func show() {
        statusItem.isVisible = true
    }

    @objc func showSettings() {
        settings?.showSettings()
    }

    /// The "Transition speed" submenu: one checkable item per preset.
    ///
    /// Hidden entirely when there is no real engine (stub engine / no
    /// Accessibility), because nothing it offers would take effect.
    private func buildSpeedSubmenu(into menu: NSMenu) {
        guard engine != nil else { return }

        speedItems = addPresetSubmenu(TransitionSpeed.self, to: speedItem, action: #selector(selectSpeed(_:)))
        menu.addItem(speedItem)
    }

    /// Give `parent` a submenu with one checkable item per preset, tagged with
    /// the preset's raw value. Returns the items so `refresh` can check one.
    private func addPresetSubmenu<Preset: StoredPreset>(
        _: Preset.Type, to parent: NSMenuItem, action: Selector
    ) -> [NSMenuItem] {
        let submenu = NSMenu()
        let items = Preset.allCases.map { preset in
            let item = NSMenuItem(title: preset.title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = preset.rawValue
            return item
        }
        items.forEach(submenu.addItem)
        parent.submenu = submenu
        return items
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
    }

    // MARK: - Actions

    @objc private func toggleEnabled() {
        // Toggle interception. The tap stays alive (so it can re-enable itself
        // after a system auto-disable); `overrideEnabled` gates whether real
        // swipes are actually suppressed and replaced (SPEC §2.2).
        interceptor.overrideEnabled.toggle()
        if interceptor.overrideEnabled && !interceptor.isRunning {
            interceptor.start()
        }
        refresh()
    }

    /// Pick a follow-finger release preset. Applies from the next swipe.
    @objc private func selectRelease(_ sender: NSMenuItem) {
        ReleaseSpeed(rawValue: sender.tag)?.persist()
        refresh()
    }

    /// Pick a transition speed. Persisted so the choice survives a relaunch.
    @objc private func selectSpeed(_ sender: NSMenuItem) {
        let speed = TransitionSpeed.from(rawValue: sender.tag)
        engine?.setTransitionSpeed(speed)
        speed.persist()
        refresh()
    }

    /// Toggle the Ctrl+Option+Left/Right global hotkeys, independent of the
    /// gesture tap (`toggleEnabled`). This is the mechanism that can conflict
    /// with third-party window-tiling shortcuts bound to the same chord.
    @objc private func toggleHotkeys() {
        guard let hotkeys else { return }
        let newValue = !HotkeyManager.enabled
        HotkeyManager.persist(enabled: newValue)
        hotkeys.applyStoredState()
        refresh()
    }

    @objc private func toggleControlArrows() {
        guard let hotkeys else { return }
        HotkeyManager.persistControlArrows(enabled: !HotkeyManager.controlArrowsEnabled)
        hotkeys.applyStoredState()
        refresh()
    }

    /// Switch between the instant swipe and the finger-tracking swipe that
    /// only speeds up the release (FollowFinger.swift).
    @objc private func toggleFollow() {
        FollowFinger.persist(enabled: !FollowFinger.enabled)
        refresh()
    }

    // AppKit saves visibility; initialization resets it on the next launch.
    @objc private func hideFromMenuBar() {
        let alert = NSAlert()
        alert.messageText = "Hide strafe from the menu bar?"
        alert.informativeText = """
            strafe stays running in the background. Swipes and keyboard \
            shortcuts keep working.

            To bring the icon back or to quit, open strafe again from \
            Applications or Spotlight.
            """
        alert.addButton(withTitle: "Hide")
        alert.addButton(withTitle: "Cancel")
        // An accessory app is never frontmost, so bring the alert forward.
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        statusItem.isVisible = false
    }

    @objc private func quit() {
        interceptor.teardown()
        NSApp.terminate(nil)
    }

    // MARK: - State

    private func refresh() {
        toggleItem.title = interceptor.overrideEnabled ? "Disable" : "Enable"
        if let engine {
            let current = engine.transitionSpeed
            speedItem.title = "Transition speed: \(current.title)"
            for item in speedItems { item.state = item.tag == current.rawValue ? .on : .off }
        }
        accessibilityItem.title = interceptor.statusDescription
        hotkeysItem.state = HotkeyManager.enabled ? .on : .off
        controlArrowsItem.state = HotkeyManager.controlArrowsEnabled ? .on : .off
        followItem.state = FollowFinger.enabled ? .on : .off
        releaseItem.isHidden = !FollowFinger.enabled
        let release = ReleaseSpeed.stored
        releaseItem.title = "Release speed: \(release.title)"
        for item in releaseItems { item.state = item.tag == release.rawValue ? .on : .off }
    }
}
