# strafe

**v0.1.2 adds menu-bar hiding, optional Space-switch hotkeys, and better Mission
Control detection on macOS 27.** It includes the Space-switching and workspace
boundary fixes from v0.1.1.
See [updating](#updating) to rebuild your installed copy.

Swiping between macOS desktop workspaces is a core part of how I personally work. I might have one Figma file open in fullscreen on one space, another open fullscreen in another space, and every other app that I am interacting with likely is in a fullscreen space dedicated to the app. It's how I prefer to work. I swipe between these tabs like a mad-man. I use this to reference a design, go back and forth between spaces quickly and frequently.

There's only one problem... If you work like this, you will know that whenever you 3-finger swipe between these spaces on macOS, there is a slight delay between when you swipe and when you can actually click on something post-swipe. That delay is slight. 150ms or so (I measured.) But 150ms fifty times in an hour is 7.5 seconds. 7.5 seconds each hour you work is about 60 seconds per day. It's death by a thousand cuts.

This is my contribution to the flow state.

— Riley Hennigh

---

When you swipe between macOS Spaces with three fingers, the system plays a
slide animation and queues your input until the transition finishes — roughly
half a second of dead time on every switch, during which clicks and keystrokes
go nowhere. strafe removes that dead time. It intercepts the swipe and jumps
straight to the neighboring Space, so the switch is instant and the new Space is
interactive immediately.

It runs as a menu-bar accessory (no Dock icon), works with your normal 3-finger
swipe, and adds keyboard shortcuts and a small CLI.

## See it

![Side-by-side: native macOS switching vs strafe](docs/media/demo-loop.gif)

## Time to interactivity

The number that matters: after you switch Spaces, how long until the landed
window actually accepts your input. macOS queues input until its transition
finishes; strafe collapses the transition, so the queue never builds.

Measured on a MacBook Pro (Apple M3 Pro, 18 GB, macOS 26.3), 20 trials per
mode, zero timeouts ([full video](docs/media/demo.mp4)):

| time to interactivity (median) | native swipe | with strafe |
|---|---|---|
| first event delivered to the landed window | 168.5 ms | 49.6 ms |
| transition complete (input unlocks) | 164.4 ms | 42.3 ms |

Native ranged 149–185 ms across trials; strafe ranged 30–79 ms — strafe's
slowest switch beat native's fastest by nearly half. Two honest caveats: the
native figures are a *lower bound* on what a human feels (the clock starts at
gesture start, and a real swipe adds your own finger-travel time on top), and
native duration grows with gentler swipe velocity — a variable strafe
eliminates entirely. Both modes are measured identically by the same harness.

Reproduce it yourself with the [bench harness](bench/), which documents the
full methodology and its caveats.

## Have your agent set it up

Copy this into Claude Code (or any coding agent) and it will handle everything
except the one click macOS reserves for you:

```text
Set up strafe (https://github.com/rileycx/strafe), a macOS utility that makes
Space switching instant. Steps:

1. Clone the repo, read SECURITY.md and check the event masks in Sources/.
   Verify that the taps exclude key-down and key-up events and that there is
   no network, subprocess or direct file access. Tell me what you found
   before proceeding.
2. Run ./Scripts/bundle.sh and move build/strafe.app to /Applications.
3. Launch it, then open System Settings > Privacy & Security > Accessibility
   so I can grant it permission. Remove any stale strafe entries first.
4. Wait for me to confirm I granted it, then check strafe's menu reports
   "Swipe interception is active". It retries automatically when permission
   becomes available; a stale grant after rebuilding may still need a relaunch.
5. Have me test a 3-finger swipe between Spaces. It should be instant.
```

The audit step is not decoration: strafe asks for Accessibility, so make your
agent verify the code before you run it. It's small enough that it actually can.

## Credit

The instant space-switching technique strafe uses — synthesizing a
high-velocity Dock-swipe `CGEvent` with near-zero progress, and intercepting
your real trackpad swipe with an active event tap — was invented and first
implemented by **jurplel** in
[InstantSpaceSwitcher](https://github.com/jurplel/InstantSpaceSwitcher) (MIT).
The concept and the original implementation are entirely jurplel's work. strafe
is an independent reimplementation of that idea; if you want the original, go
give InstantSpaceSwitcher a star. See [LICENSE](LICENSE) for the full
acknowledgment and their copyright notice.

The macOS 27 gesture payload support is adapted from
[joshuarli/iss](https://github.com/joshuarli/iss) (0BSD), which identified the
embedded IOHID data now required for synthetic Space switches.

## Install

strafe is distributed as source only — there is no prebuilt binary to trust.
You build the code you can read. That means you need Apple's command line tools
(`xcode-select --install`, a ~1.5 GB one-time download) and a Swift 6.3 or newer
toolchain.

```bash
git clone https://github.com/rileycx/strafe strafe && cd strafe
./Scripts/install.sh
```

`install.sh` builds `strafe.app`, copies it to `/Applications`, launches it, and
opens the Accessibility pane. Grant permission there, then check the menu for
**Swipe interception is active**. strafe checks permission and tap health once
a second and retries failed creation automatically. After replacing an ad-hoc
signed build, macOS may still require a fresh permission grant and relaunch.

Read the script first if you like; it's about 90 lines and does nothing
privileged.
If you'd rather do it by hand, `./Scripts/bundle.sh` just builds
`build/strafe.app` and leaves it there for you to drag over yourself.

One wrinkle worth knowing: the bundle is ad-hoc signed, and ad-hoc signatures
are content-based. Every rebuild looks like a *different* app to macOS, so
after you update you will have to re-grant Accessibility and delete the stale
entry from the list.

The app uses Swift and C with no third-party dependencies. See
[SECURITY.md](SECURITY.md) for the source audit and verification commands.


## Updating

From your existing clone:

```bash
git pull --ff-only
./Scripts/install.sh
```

Because local builds are ad-hoc signed, remove the old strafe entry in
**System Settings › Privacy & Security › Accessibility**, add the updated
`/Applications/strafe.app`, and enable it. Quit and reopen strafe afterward.

Version 0.1.1 uses the new gesture format only on macOS 27 and later. Earlier
versions retain the original switching path and the minimum remains macOS 15.
This update was tested on macOS 27.0; older macOS versions have not been retested.

## Usage

- **3-finger swipe** — just works once strafe is running and has Accessibility.
  Swipe left/right between Spaces and the switch is instant.
- **Keyboard** — `ctrl`+`opt`+`←` and `ctrl`+`opt`+`→` switch Spaces by default.
  Open **Settings…** from the menu-bar icon to record a shortcut for each
  direction. Use Command, Control, or Option with a key, or a function key;
  Escape cancels recording. Changes apply immediately and survive a restart.
  Shortcuts can be cleared or restored to defaults. Duplicate shortcuts and
  registration conflicts are reported without replacing the previous binding.
  Toggle **Custom Space shortcuts** in the menu bar or use `strafe hotkeys off`
  and `strafe hotkeys on`. This setting only controls the customizable pair.
- **Control + ← / →** *(off by default)* — enable **Use strafe for Control + ← / →**
  in Settings or the menu bar, or run `strafe control-arrows on`. Leave both
  **Move left a space** and **Move right a space** enabled on their default
  keys in macOS Keyboard Shortcuts › Mission Control. Choose **Instant** for
  the fastest switch. Other transition speeds apply here too.

  While you hold Control alone, strafe temporarily pauses those two shortcuts
  in memory and uses its own pair. Releasing Control restores them. If strafe
  crashes or is force-quit during that pause, reopen it to restore them or log
  out and back in. Run `strafe control-arrows off` to turn the option off.
  A very fast chord can still take the native path before the observer runs.
- **Settings…** — open strafe from Applications or Spotlight, choose Settings
  from the menu bar, or press Command-comma while strafe is active. Login launches stay
  quiet. Use ⌘W to close Settings, ⌘M to minimize, or ⌘H to hide strafe.
  Closing Settings leaves strafe running.
- **Menu bar** — click the strafe icon to enable/disable interception, check
  whether swipe interception is actually active, and see which version you're running
  and where to get a newer one.
- **Transition speed** *(Settings › Space transitions, or menu bar › Transition speed)*
  — applies to keyboard shortcuts, and to trackpad swipes unless Follow finger
  is on. If instant is too abrupt, you can trade some of it back for animation,
  or turn on Follow finger (below) to keep the native finger-tracking slide:

  | preset | measured | what it is |
  | --- | --- | --- |
  | Instant | ~40 ms | the default: no slide at all |
  | Quick | ~80 ms | a hint of motion |
  | Smooth | ~110 ms | a visible but short slide |

  The table shows measurements on macOS 26.3. On macOS 27 with a known Space
  count, Quick and Smooth animate the full distance over 30 and 60 ms before
  release. Total switch time also depends on the Dock. Changes from the menu,
  Settings, or `strafe speed` apply to the running app.

- **Follow finger while swiping** *(menu bar, Settings › Trackpad gestures, or
  `strafe follow on|off`)* — an alternative to the instant swipe. Your real
  swipe passes through, so the Space slides under your fingers and you can drag
  partway and go back. When you lift your fingers, strafe raises the release
  velocity to shorten the remaining animation. A short flick still switches.
  A slow drag switches at halfway and otherwise snaps back. At the first or last Space,
  macOS's own rubber-band is left alone. Off by default. Transition speed
  still applies to keyboard shortcuts.

  **Release speed** *(Settings › Trackpad gestures, menu bar, or
  `strafe release [preset]`)* sets how quickly that slide settles. Choose
  Gentle, Smooth (the default), Quick, or Instant. **Flick sensitivity** in
  Settings ranges from 50% to 300%. Increase it to switch with lighter
  flicks. It starts at 100% and leaves the halfway point unchanged.

- **Hide from menu bar** *(menu bar › Hide from menu bar)* — hide the strafe
  icon from the menu bar. The app keeps running: swipes and shortcuts still work.
  Reopening strafe restores the icon and brings Settings to the front.
  The icon also returns on every fresh launch.
- **CLI:**

  ```
  strafe switch left|right   # switch once and exit
  strafe settings            # open settings for the running app, or start it
  strafe status              # print accessibility / tap status
  strafe speed [preset]      # show or set transition speed
  strafe hotkeys [on|off]    # show or set custom Space shortcuts
  strafe control-arrows [on|off]  # show or set Control + Left/Right
  strafe follow [on|off]     # show or set finger-tracking swipes
  strafe release [preset]    # show or set the follow-finger release speed
  strafe                     # start the menu-bar app
  ```

## Permissions

strafe requests **Accessibility** to replace the slow animated swipe. The
active event tap sees only trackpad gesture and dock-control events.

Opting into Control + ← / → adds a passive observer for modifier changes.
Neither tap receives key-down or key-up events. Carbon delivers registered
shortcuts. The local shortcut recorder receives keys only while recording in
strafe's focused Settings window. If modifier access is unavailable, Settings
shows a warning and the macOS shortcuts stay in place.

strafe has no networking, telemetry, direct file access or subprocess code.
It saves settings and a temporary shortcut recovery marker. AppKit saves
menu-bar icon visibility, which strafe resets on launch. See
[SECURITY.md](SECURITY.md) for details.

To revoke: **System Settings › Privacy & Security › Accessibility**, and toggle
strafe off (or remove it from the list).

## Uninstall

1. Quit strafe from its menu-bar menu. If it crashed while Control was held,
   reopen it first so it can restore the macOS shortcuts.
2. Delete `strafe.app`.
3. Remove its entry from **System Settings › Privacy & Security ›
   Accessibility**.
4. Remove saved settings: `defaults delete com.rileycx.strafe`.

That's everything. strafe writes no caches or databases; the saved menu settings
are the only app data it can leave behind.

## How it works

macOS generates a "Dock swipe" event for a real 3-finger horizontal swipe.
strafe posts a synthetic one with an artificially near-zero *progress* and a
very high *velocity*. The high velocity makes the WindowServer treat the gesture
as a flick and skip the slide animation, jumping instantly to the neighboring
Space. At the same time an active event tap suppresses your real swipe so the OS
never runs its own animated version.

With **Follow finger while swiping** on, macOS animates the swipe under your
fingers. strafe replaces the release with a copy carrying a faster velocity
toward the Space the slide should settle on. On macOS 27 that velocity lives in the event's
embedded IOHID payload, so strafe rewrites it there. For the field-by-field
derivation of both modes, read [docs/SPEC.md](docs/SPEC.md).

## Requirements

- macOS 15 or newer
- Apple Silicon (that is what strafe is built and tested on)

### macOS 27 compatibility

If an older build opens but swipes do nothing on macOS 27, rebuild and install
the current source. macOS 27 requires an embedded IOHID payload on synthetic
gestures, and the Dock reads a synthetic gesture's direction in the Natural
scrolling orientation. This build handles both at runtime (it checks the
Natural scrolling setting each time it posts), retaining the existing gesture
format on earlier macOS versions.

If all transition speeds look identical on v0.1.2, rebuild from `main`. That
release could mistake a visible Dock for Mission Control and let macOS handle
every swipe. Check **Swipe interception is active** and turn off **Follow
finger while swiping** when comparing speeds. With that option on, the
trackpad uses **Release speed** instead.

If switches run backwards or get stuck at a desktop edge on v0.1.2, rebuild
from `main`. The current source handles both Natural scrolling settings and
discards a predicted position after one second without a Space change.

Immediately after Mission Control, a swipe can still show the native slide.
The Dock can ignore synthetic switches while it closes. strafe lets macOS
handle the gesture when it sees the overlay and for 600 ms after the last
sighting. It never replays that swipe later.

After replacing an ad-hoc signed build, remove the stale strafe entry in
**System Settings › Privacy & Security › Accessibility**, add the updated
`/Applications/strafe.app`, enable it, and relaunch strafe.

The timings above were measured on macOS 26.3; they are not macOS 27 benchmarks.

## Acknowledgments

Thanks to these contributors.

- [@eriko13](https://github.com/eriko13) for the modifier-only Control + arrow
  approach and recovery tests adapted from [#14](https://github.com/rileycx/strafe/pull/14).
- [Lewis Wood (@lewisdoesstuff)](https://github.com/lewisdoesstuff) for
  follow-finger swipes and release speed in [#18](https://github.com/rileycx/strafe/pull/18).
- [@B3rK-3](https://github.com/B3rK-3) for flick sensitivity, drag handling
  and paced transitions adapted from [#19](https://github.com/rileycx/strafe/pull/19).
- [@lenard-d](https://github.com/lenard-d) for the Dock and Mission Control
  fixes, app icon, Settings shortcuts, and launch behavior in
  [#23](https://github.com/rileycx/strafe/pull/23),
  [#24](https://github.com/rileycx/strafe/pull/24),
  [#25](https://github.com/rileycx/strafe/pull/25),
  [#26](https://github.com/rileycx/strafe/pull/26), and
  [#27](https://github.com/rileycx/strafe/pull/27).
- [Maroun Najjar (@thecolormaroun)](https://github.com/thecolormaroun) for the
  Space-switch hotkey toggle in [PR #4](https://github.com/rileycx/strafe/pull/4).
- [Matteo Sandrin (@matteosandrin)](https://github.com/matteosandrin) for menu-bar
  hiding in [PR #5](https://github.com/rileycx/strafe/pull/5).
- [Ozair Khan (@Ozdotdotdot)](https://github.com/Ozdotdotdot) for investigating
  macOS 27 support and contributing the Mission Control detection fix in
  [PR #2](https://github.com/rileycx/strafe/pull/2), adapted in
  [PR #6](https://github.com/rileycx/strafe/pull/6).

## License

MIT — Copyright (c) 2026 Riley Hennigh. See [LICENSE](LICENSE), which also
carries the acknowledgment and MIT notice for jurplel's InstantSpaceSwitcher.
