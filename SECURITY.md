# Security

strafe holds macOS Accessibility permission and installs a system-wide event
tap. That is a lot of trust to ask for, so this document states exactly what
strafe can and cannot do, and how to verify each claim. The references use
function names so they stay searchable when code moves. Count the Swift and C source
with `wc -l Sources/strafe/*.swift Sources/CStrafe/*.[ch] Sources/CStrafe/include/*.h`.

**Build the executable from source.** The two files in `Resources/` are icon
assets. Check the catalog with `xcrun assetutil --info Resources/Assets.car`
and the fallback with `file Resources/*.icns`. The bundle script copies them
to `Contents/Resources` and signs the locally compiled executable and bundle.
Updating means pulling this repository and building again.

This is also why the CI configuration holds no secrets. GitHub Actions
(`.github/workflows/ci.yml`) runs with `permissions: contents: read`, builds,
and verifies an ad-hoc bundle — there is no signing identity or publishing
credential anywhere in this repository to steal.

---

## What strafe can do

strafe installs one active `CGEventTap` with Accessibility permission.
It covers **only gesture and dock-control events**. A separate, optional
passive tap observes modifier changes when Control + arrows is enabled.

- **Tap mask definition:** `Sources/CStrafe/CStrafe.c`, function
  `strafe_tap_event_mask()`:

  ```c
  uint64_t strafe_tap_event_mask(void) {
      return (1ULL << kCGSEventGesture) | (1ULL << kCGSEventDockControl);
  }
  ```

  That is `(1<<29) | (1<<30)` — the two private trackpad-gesture event types
  and nothing else. There is no `kCGEventKeyDown`/`kCGEventKeyUp` bit. There is
  no setting that widens this mask.

- **Why keys are excluded — determination comment:** immediately above that
  function in `Sources/CStrafe/CStrafe.c` (the `KEY-EVENTS-IN-MASK
  DETERMINATION` block) documents that an earlier revision
  masked key events, that they were never acted on, and that they were
  removed. The tap now wakes only on real space-swipe gestures.

- `SwipeInterceptor.recoverIfNeeded` calls `SystemEventTap.gestures` in
  `Sources/strafe/EventTap.swift`. This installs the gesture tap with
  `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
  options: .defaultTap, eventsOfInterest: mask, ...)` where `mask` comes
  straight from `strafe_tap_event_mask()` above.

  A once-per-second timer checks Accessibility trust and the existing tap's
  validity and enabled state. It retries failed creation, recovers disabled
  taps, and releases invalid taps before replacing them. The timer reads no
  input events and never widens the mask. Disabling or tearing down the
  interceptor stops the timer.

**The system-wide gesture tap cannot observe what you type.**
A key event fails the `cgsType == dockControl || cgsType == gesture` guard
(`SwipeInterceptor.handle`) and is passed straight through, but in
practice a key event is never even delivered to the callback because it is not
in the tap's mask. The settings shortcut recorder receives key events only
while recording in strafe's own focused window. It saves the chosen key code
and modifier flags, not a history of input, and installs no global keyboard
monitor or additional event tap.

### Optional Control + arrow switching

This feature is **off by default**. `SystemEventTap.modifiers` in
`Sources/strafe/EventTap.swift` uses [`.listenOnly`](https://developer.apple.com/documentation/coregraphics/cgeventtapoptions/listenonly)
with the single mask bit for [`.flagsChanged`](https://developer.apple.com/documentation/coregraphics/cgeventtype/flagschanged).
The callback reads the modifier flags and returns the original event. There
is no key-down or key-up bit. Only the two registered Carbon activations
trigger a switch. The app also checks the current modifier flags at startup
and when recovering, including once per second during a pause to catch a
missed release. It records no modifier history.

While Control alone is held, `ControlArrowInterceptor` checks for Mission
Control and registers Control + Left and Control + Right. Both native bindings
must be enabled with their original mappings. If the observer, permission,
mappings or registrations are unavailable, strafe leaves the pair alone.

`Sources/CStrafe/SpaceShortcuts.c` uses three weak-imported WindowServer
functions. `CGSGetSymbolicHotKeyValue` checks the mappings and
`CGSIsSymbolicHotKeyEnabled` checks the live state of shortcuts 79 and 81.
`CGSSetSymbolicHotKeyEnabled` briefly pauses and restores them in memory.
strafe never edits `com.apple.symbolichotkeys`. It restores the pair on
release, extra modifiers, a tap interruption, recording, permission loss,
disable or normal quit. A partial failure triggers a rollback.

A crash or force-quit during a pause can leave shortcuts disabled until
relaunch or logout. Before pausing, `SystemSpaceShortcuts` writes a two-bit
restore marker in strafe's own preferences. It clears each bit once the
corresponding shortcut is back or has been remapped. Failed restores are
retried, including on launch with the feature turned off.

### Exactly what event data strafe touches

For the gesture events it does see, strafe reads a small fixed set of fields via
the wrappers in `Sources/CStrafe/CStrafe.c`:

- CGS event type (field 55) — `strafe_event_cgs_type`
- IOHID gesture type (field 110) — `strafe_event_hid_type`
- swipe motion axis (field 123) — `strafe_event_swipe_motion`
- gesture phase (field 132) — `strafe_event_gesture_phase`
- swipe progress (field 124) — `strafe_event_swipe_progress`
- swipe velocity X (field 129) — `strafe_event_swipe_velocity_x`
- source process id — `strafe_event_source_pid`

That is the entire surface of event data strafe inspects: enough to tell a real
horizontal 3-finger space swipe from anything else, and its direction. No
coordinates, no window contents, no clipboard, no key codes.

On macOS 27 and later, `Sources/CStrafe/IOHIDPayload.c` also serializes synthetic
events in memory to attach the raw IOHID payload required by the Dock (field
4205). Its position, phase, progress, and velocity values come from the event
strafe constructs, not recorded trackpad data. This code is adapted from
joshuarli/iss (0BSD; see LICENSE). It adds no permissions, input event types,
network access, or file access. The real swipe's terminal event is passed
through after a replacement switch so the Dock can finish its gesture state.
strafe clears the terminal motion in both the gesture fields and a validated
copy of the embedded payload. If it cannot find the payload it clears the
gesture fields alone. At the first or last Space, strafe suppresses the
entire blocked swipe, including its terminal event, to prevent a bounce-back.

With **Follow finger while swiping** on (off by default), strafe passes through
the real swipe and replaces only its terminal `ended` event with a copy
carrying a different release velocity
(`strafe_copy_with_release_velocity`, `Sources/CStrafe/CStrafe.c`). On
macOS 27 and later that copy is made by serializing the real event in memory,
locating its existing IOHID payload (field 4205), and rewriting the velocity in
it (`strafe_create_event_with_payload_motion`,
`Sources/CStrafe/IOHIDPayload.c`). The serialized copy stays in memory for
that call. The parser checks event sizes, types and counts before editing a
velocity record or adding a missing one. To choose the direction, strafe uses
the progress and velocity fields above, the time of the most recent motion in
the current gesture and the current Space count and index. The timing and
motion samples are discarded when the gesture ends or is cancelled.

Beyond the swipe event itself, strafe also calls `CGWindowListCopyWindowInfo`
(reading window owner names and layer numbers, to detect whether Exposé/Mission
Control is open so it can pass real swipes through — `strafe_is_expose_active`,
`Sources/CStrafe/CStrafe.c`) and reads the current cursor location to
pick which display to switch on (`copy_cursor_display_identifier`, same file).
strafe discards the window list and the cursor position after that decision.

On macOS 27 and later, strafe also reads one system preference when it posts a
switch: `com.apple.swipescrolldirection` (the **Natural scrolling** checkbox),
via `CFPreferencesCopyAppValue` in `natural_scrolling_enabled`,
`Sources/CStrafe/CStrafe.c`. The Dock reads a synthetic gesture's direction in
that orientation, so strafe needs it to post the correct sign. It is read, used
for that one event, and discarded; strafe never writes it.

On macOS 27 and later, the visible Dock bar also has a layer-20 window. For
that layout, strafe checks for an on-screen WindowManager window as well.
Older systems keep the layer-18 requirement. strafe checks at the start of
horizontal swipes and, on macOS 27, at the start and end of vertical Dock
gestures. The optional Control + arrow feature checks when Control is
pressed alone and on a shortcut activation. strafe retains a short deadline
in memory so the Dock can finish
closing Mission Control. There is no background polling of windows.

---

## What strafe never does

Each of these is verifiable with a single grep over `Sources/`.

- **No network code, at all.** strafe never opens a socket, makes an HTTP
  request, or resolves a host.

  ```
  grep -rniE 'URLSession|NSURL|Network|CFSocket|socket|curl|http://|https://' Sources/
  ```

  Zero hits.

- **No third-party dependencies.** `Package.swift` declares no `dependencies`
  and no `.package(...)` entries — only Apple system frameworks
  (`ApplicationServices`, `CoreFoundation`, `CoreGraphics`, `IOKit`).

- **No analytics or telemetry.** strafe writes only to the process's own
  `stderr` (`grep -rn FileHandle.standardError Sources/`) and `stdout` (the
  CLI readout in `Permissions.printStatus` and `main.swift`). Nothing batches,
  serializes, or transmits usage.

- **No auto-update, and no update check.** strafe never downloads or executes
  anything. There is no updater, no Sparkle, no download URL, and nothing that
  asks a server whether a newer version exists (all covered by the network grep
  above). It cannot notify you of an update because it cannot reach the network
  at all; the menu bar just states the running version and where the source
  lives. Updating means pulling this repository and building again.

- **No dynamic loading.** strafe does not `dlopen`/`dlsym` anything. The private
  CGS symbols it uses are weak-imported at link time and guarded by an address
  check in `CStrafe.c` and `SpaceShortcuts.c`.

  ```
  grep -rniE 'dlopen|dlsym' Sources/    # zero hits
  ```

- **No file access.** strafe opens no files. There are no `FileManager`,
  `contentsOfFile`, `fopen`, or write calls in `Sources/`
  (`grep -rniE 'FileManager|contentsOfFile|fopen|write\(toFile' Sources/` — zero
  hits). The one indirect exception is `UserDefaults`, which macOS backs with a
  plist — see the persistence bullet below.

- **No subprocess execution.** strafe spawns no processes. Unlike some prior
  art, it does **not** shell out to `tccutil` or anything else
  (`grep -rniE 'Process\(\)|/usr/bin|/bin/|tccutil' Sources/` — no spawns).

- **Persistence is limited to settings and shortcut recovery.** strafe stores no databases and no
  caches. Its `UserDefaults` values include `transitionSpeed` (the selected
  transition preset), `spaceHotkeysEnabled` (custom shortcuts), `controlArrowsEnabled`
  (the opt-in native pair), `pendingSpaceShortcutRestore` (temporary recovery marker),
  `spaceShortcut.left` / `spaceShortcut.right` (a key code and modifier flags,
  or a cleared shortcut), and `followFinger`, `releaseSpeed` and
  `flickSensitivity` (the follow-finger settings). See `TransitionSpeed.swift`, `HotkeyManager.swift`,
  `KeyboardShortcut.swift`, and `FollowFinger.swift`. The `StoredPreset` protocol
  in `Preferences.swift` handles preset storage. The gesture tap mask is fixed.
  Keyboard shortcuts use Carbon `RegisterEventHotKey`, a separate mechanism
  that delivers only registered shortcut activations.

  Reads and writes go through one accessor, so the two launch modes
  (`strafe.app` and the bare CLI, which has no bundle id) cannot land in
  different plists:

  ```
  grep -rn 'Preferences.store' Sources/   # settings and cache synchronization
  grep -rn 'UserDefaults(' Sources/       # one hit: the suite in Preferences.swift
  ```

  AppKit also saves menu-bar item visibility automatically when the icon is
  hidden or shown. strafe resets visibility on every fresh launch, so hiding
  the icon only lasts until the app is reopened or restarted.

  Changing the hotkey setting flushes the shared preference and posts a local
  `DistributedNotificationCenter` notification in the same login session.
  It carries no payload. A running strafe rereads its own preference and
  updates its Carbon registrations and optional modifier observer. It ignores
  notification data.

  Changing a motion preset or the follow-finger toggle sends a separate
  payload-free notification. The app reloads these values from the same
  preferences domain and refreshes its controls.

  `strafe settings` sends a separate payload-free local notification to open
  the resident app's settings window. It cannot change settings or permissions.

  No usage data, no history, no coordinates are stored.
  Deleting `strafe.app` leaves behind only that plist, which
  `defaults delete com.rileycx.strafe` removes (see README → Uninstall).

---

## Why strafe needs Accessibility

macOS only allows a process to create an **active** session-level event tap
(one that can suppress or modify events) if that process is trusted for
Accessibility. strafe's whole mechanism is to intercept your real 3-finger
space swipe, suppress the slow animated version, and post a faster synthetic
dock swipe in its place — that requires an active tap, which requires
Accessibility. Every transition preset uses the same gesture tap. **Follow
finger while swiping** uses that tap to replace the real swipe's release
event with a faster copy. See `Sources/strafe/Permissions.swift` for
the trust check (`AXIsProcessTrusted` / `AXIsProcessTrustedWithOptions`), which
is the only permission strafe requests.

strafe makes no explicit Input Monitoring request. If macOS denies modifier
access, the optional Control + arrow feature leaves the system pair in place.
There are no Full Disk Access or Screen Recording requests.

---

## How to verify

```bash
git clone https://github.com/rileycx/strafe strafe && cd strafe

# 1. Build from source (~30s). No dependencies to resolve.
swift build

# 2. Count the codebase yourself.
wc -l Sources/strafe/*.swift Sources/CStrafe/*.[ch] Sources/CStrafe/include/*.h

# 3. Confirm zero network / dynamic-loading / subprocess code.
grep -rniE 'URLSession|NSURL|Network|CFSocket|socket|curl|http://|https://|dlopen|dlsym' Sources/
grep -rniE 'Process\(\)|tccutil|/usr/bin|/bin/' Sources/

# 4. Inspect the separate gesture and modifier masks and registration paths.
grep -rnE 'strafe_tap_event_mask|modifierMask|tapCreate|RegisterEventHotKey' Sources/

# 5. Inspect settings storage.
grep -rn 'Preferences.store' Sources/
```

For the deep dive on exactly which private CGEvent fields are used and why, read
`docs/SPEC.md`. Caveat: `docs/SPEC.md` documents the upstream reference
implementation strafe was reimplemented from. Its `tccutil` call, global
shortcut recorder and key-down/up tap masks are absent from strafe.

---

## Reporting a vulnerability

Please report security issues through GitHub's private vulnerability reporting:
open the repository's **Security** tab and choose **Report a vulnerability**.
This keeps the report private until a fix is available. There is no email
contact for security reports.
