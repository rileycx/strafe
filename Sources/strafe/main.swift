import AppKit

// MARK: - Entry point
//
// With CLI args -> headless mode (call the engine directly, print, exit).
// With no args  -> start the menu-bar NSApplication.

/// The engine seam. `GestureSwitchEngine` posts real synthetic dock-swipe
/// gestures (SPEC §1). `StubSwitchEngine` remains available for tests / dry runs.
let engine = GestureSwitchEngine()

let args = Array(CommandLine.arguments.dropFirst())

if args.isEmpty || args == ["settings"] {
    if args == ["settings"], NSRunningApplication.runningApplications(withBundleIdentifier: Preferences.domain)
        .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.rileycx.strafe.showSettings"), object: Preferences.domain,
            userInfo: nil, deliverImmediately: true)
    } else {
        runMenuBarApp(engine: engine, openSettings: args == ["settings"])
    }
} else {
    exit(runCLI(args, engine: engine))
}

// MARK: - CLI mode

func runCLI(_ args: [String], engine: GestureSwitchEngine) -> Int32 {
    let argument = args.dropFirst().first
    switch args.first {
    case "switch":
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data("usage: strafe switch left|right\n".utf8))
            return 2
        }
        let direction: SwitchDirection
        switch args[1] {
        case "left": direction = .left
        case "right": direction = .right
        default:
            FileHandle.standardError.write(Data("unknown direction '\(args[1])' (expected left|right)\n".utf8))
            return 2
        }
        // Honor the persisted transition speed, same as the menu-bar app, so
        // `strafe switch` and a real swipe look identical.
        engine.setTransitionSpeed(TransitionSpeed.stored)
        do {
            try engine.switchSpace(direction)
            // A ramped switch posts asynchronously; returning here exits the
            // process, so drain it first or the gesture never finishes.
            engine.waitForPendingSwitch()
            // `CGEventPost` hands the event to the WindowServer asynchronously.
            // Returning here exits immediately, and an exit that close behind the
            // post loses the gesture — measured: without this pause `strafe
            // switch` posts successfully and nothing moves. The menu-bar app
            // never hits this because it stays alive.
            usleep(120_000)
            return 0
        } catch {
            FileHandle.standardError.write(Data("switch failed: \(error)\n".utf8))
            return 1
        }

    case "status":
        // This process cannot report the resident app's event tap. CGS symbol
        // resolution is the capability check per SPEC §1.1 / §6.
        Permissions.printStatus(cgsAvailable: engine.cgsAvailable)
        return 0

    case "speed":
        // The running app reloads the same preset the menu and Settings use.
        return showOrSetPreset(TransitionSpeed.self, label: "transition speed", argument: argument)

    case "hotkeys":
        // Persist the setting and notify any running menu-bar app to apply it.
        return showOrSetToggle(label: "space-switch hotkeys", argument: argument,
                               current: { HotkeyManager.enabled }, persist: HotkeyManager.persist(enabled:))

    case "control-arrows":
        return showOrSetToggle(label: "control arrows", argument: argument,
                               current: { HotkeyManager.controlArrowsEnabled },
                               persist: HotkeyManager.persistControlArrows(enabled:))

    case "release":
        // Follow-finger release speed; read by the running app on each swipe.
        return showOrSetPreset(ReleaseSpeed.self, label: "release speed", argument: argument)

    case "follow":
        // Read by the running app at the start of each swipe; no restart needed.
        return showOrSetToggle(label: "follow finger", argument: argument,
                               current: { FollowFinger.enabled }, persist: FollowFinger.persist(enabled:))

    default:
        FileHandle.standardError.write(Data("""
        strafe — near-instant macOS Spaces switching

        usage:
          strafe                      start the menu-bar app
          strafe settings             open the settings window
          strafe switch left|right    switch space once and exit
          strafe status               print accessibility / tap status
          strafe speed [preset]       show or set the swipe transition speed
          strafe hotkeys [on|off]     show or set custom keyboard shortcuts
          strafe control-arrows [on|off]  use strafe for Control + Left/Right (default off)
          strafe follow [on|off]      show or set finger-tracking swipes
          strafe release [preset]     show or set the follow-finger release speed

        """.utf8))
        return 2
    }
}

/// `strafe <command> [preset]`: list a preset setting, or store a new choice.
private func showOrSetPreset<Preset: StoredPreset>(_: Preset.Type, label: String, argument: String?) -> Int32 {
    guard let argument else {
        let current = Preset.stored
        print("\(label): \(current.title)")
        let width = Preset.allCases.map(\.name.count).max() ?? 0
        for preset in Preset.allCases {
            let mark = preset == current ? "*" : " "
            let pad = String(repeating: " ", count: width - preset.name.count)
            print("  \(mark) \(preset.name)\(pad)  \(preset.title)")
        }
        return 0
    }
    guard let preset = Preset(name: argument) else {
        let names = Preset.allCases.map(\.name).joined(separator: "|")
        FileHandle.standardError.write(Data(
            "unknown speed '\(argument)' (expected \(names))\n".utf8))
        return 2
    }
    preset.persist()
    print("\(label): \(preset.title)")
    return 0
}

/// `strafe <command> [on|off]`: print an on/off setting, or store a new value.
private func showOrSetToggle(label: String, argument: String?,
                             current: () -> Bool, persist: (Bool) -> Void) -> Int32 {
    guard let argument else {
        print("\(label): \(current() ? "on" : "off")")
        return 0
    }
    guard argument == "on" || argument == "off" else {
        FileHandle.standardError.write(Data(
            "unknown value '\(argument)' (expected on|off)\n".utf8))
        return 2
    }
    persist(argument == "on")
    print("\(label): \(argument)")
    return 0
}

// MARK: - Menu-bar app mode

@MainActor
func runMenuBarApp(engine: GestureSwitchEngine, openSettings: Bool = false) {
    let app = NSApplication.shared
    // LSUIElement is also set in Info.plist; set it here so running the raw
    // binary (unbundled) still behaves as an accessory with no dock icon.
    app.setActivationPolicy(.accessory)

    let delegate = AppDelegate(engine: engine, openSettings: openSettings)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let engine: GestureSwitchEngine
    private var interceptor: SwipeInterceptor!
    private var hotkeys: HotkeyManager!
    private var statusItem: StatusItemController!
    private let openSettingsOnLaunch: Bool
    private var settingsObserver: (any NSObjectProtocol)?
    private var spaceObserver: (any NSObjectProtocol)?

    init(engine: GestureSwitchEngine, openSettings: Bool = false) {
        self.engine = engine
        self.openSettingsOnLaunch = openSettings
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let openedInteractively = AppMenu.opensSettings(
            for: NSAppleEventManager.shared().currentAppleEvent, hidden: NSApp.isHidden
        )

        // Prompt for accessibility up front so the tap can be created.
        Permissions.checkAccessibility(prompt: true)

        interceptor = SwipeInterceptor(engine: engine, releaseSpeed: { FollowFinger.activeReleaseSpeed },
                                       flickSensitivity: { FollowFinger.flickSensitivity })

        let arrows = ControlArrowInterceptor(engine: engine, useNative: interceptor.shouldUseNativeSwitch)
        hotkeys = HotkeyManager(engine: engine, controlArrows: arrows)
        hotkeys.start()

        statusItem = StatusItemController(interceptor: interceptor, engine: engine, hotkeys: hotkeys)
        NSApp.mainMenu = AppMenu.make(settingsTarget: statusItem)
        settingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.rileycx.strafe.showSettings"), object: Preferences.domain, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.statusItem?.showSettings() }
        }

        // SPEC §2.4 / §5: reset the prediction dictionary to live CGS data
        // whenever the OS reports a real space change, so rapid repeated swipes
        // don't overshoot bounds or snap back off a stale predicted index.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [engine] _ in
            engine.resetPredictions()
        }

        interceptor.start()
        if openSettingsOnLaunch || openedInteractively { statusItem.showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Reopening is also how users restore a hidden menu bar item.
        statusItem?.show()
        statusItem?.showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        interceptor?.teardown()
        hotkeys?.stop()
        if let settingsObserver { DistributedNotificationCenter.default().removeObserver(settingsObserver) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
    }
}
