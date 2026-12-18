// Optional Control+arrow support, adapted from eriko13's PR #14.
// Read and change only the two live WindowServer Space shortcuts. No writes
// to com.apple.symbolichotkeys. All private entry points are optional.
#include "CStrafe.h"
#include <Carbon/Carbon.h>

extern bool CGSIsSymbolicHotKeyEnabled(int32_t key) __attribute__((weak_import));
extern CGError CGSGetSymbolicHotKeyValue(int32_t key, int32_t *character,
                                        int32_t *keyCode, int32_t *flags) __attribute__((weak_import));
extern CGError CGSSetSymbolicHotKeyEnabled(int32_t key, bool enabled) __attribute__((weak_import));

static int32_t shortcut_id(StrafeDirection direction) {
    return direction == StrafeDirectionLeft ? 79 : 81;
}

StrafeShortcutState strafe_space_shortcut_state(StrafeDirection direction) {
    if (direction != StrafeDirectionLeft && direction != StrafeDirectionRight) return StrafeShortcutUnavailable;
    if (!CGSIsSymbolicHotKeyEnabled || !CGSGetSymbolicHotKeyValue || !CGSSetSymbolicHotKeyEnabled) {
        return StrafeShortcutUnavailable;
    }
    int32_t character = 0, keyCode = 0, flags = 0;
    int32_t key = shortcut_id(direction);
    if (CGSGetSymbolicHotKeyValue(key, &character, &keyCode, &flags) != kCGErrorSuccess) {
        return StrafeShortcutUnavailable;
    }
    // Arrow key mappings can also carry the function and numeric-pad bits.
    int32_t expected = direction == StrafeDirectionLeft ? kVK_LeftArrow : kVK_RightArrow;
    uint32_t modifiers = (uint32_t)flags & ~(uint32_t)(kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad);
    if (keyCode != expected || modifiers != kCGEventFlagMaskControl) {
        return StrafeShortcutRemapped;
    }
    return CGSIsSymbolicHotKeyEnabled(key) ? StrafeShortcutEnabled : StrafeShortcutDisabled;
}

bool strafe_set_space_shortcut_enabled(StrafeDirection direction, bool enabled) {
    if (!CGSSetSymbolicHotKeyEnabled || !CGSIsSymbolicHotKeyEnabled) return false;
    StrafeShortcutState state = strafe_space_shortcut_state(direction);
    if (state != StrafeShortcutEnabled && state != StrafeShortcutDisabled) return false;
    if ((state == StrafeShortcutEnabled) == enabled) return true;
    int32_t key = shortcut_id(direction);
    return CGSSetSymbolicHotKeyEnabled(key, enabled) == kCGErrorSuccess &&
           CGSIsSymbolicHotKeyEnabled(key) == enabled;
}
