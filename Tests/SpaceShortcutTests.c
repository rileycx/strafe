#include "CStrafe.h"
#include <Carbon/Carbon.h>
#include <assert.h>
#include <stdio.h>

// Tests/run.sh renames all three private imports at compile time. No call
// can change the test machine's WindowServer state.
static int32_t expectedID;
static int32_t keyCode;
static int32_t flags;
static bool enabled;
static bool readFails;
static bool writeFails;
static bool writeIgnored;
static int writes;

bool testShortcutEnabled(int32_t key) {
    assert(key == expectedID);
    return enabled;
}

CGError testGetShortcut(int32_t key, int32_t *character, int32_t *code, int32_t *mods) {
    assert(key == expectedID);
    *character = 0xffff;
    *code = keyCode;
    *mods = flags;
    return readFails ? kCGErrorFailure : kCGErrorSuccess;
}

CGError testSetShortcut(int32_t key, bool value) {
    assert(key == expectedID);
    writes++;
    if (writeFails) return kCGErrorFailure;
    if (!writeIgnored) enabled = value;
    return kCGErrorSuccess;
}

static void testDirection(StrafeDirection direction, int32_t key, int32_t code) {
    expectedID = key;
    enabled = true;
    writes = 0;
    keyCode = code;
    flags = kCGEventFlagMaskControl;
    assert(strafe_space_shortcut_state(direction) == StrafeShortcutEnabled);
    flags |= kCGEventFlagMaskNumericPad;
    assert(strafe_space_shortcut_state(direction) == StrafeShortcutEnabled);
    flags |= kCGEventFlagMaskSecondaryFn;
    assert(strafe_space_shortcut_state(direction) == StrafeShortcutEnabled);
    flags |= kCGEventFlagMaskAlternate;
    assert(strafe_space_shortcut_state(direction) == StrafeShortcutRemapped);
    assert(!strafe_set_space_shortcut_enabled(direction, false));
    flags = kCGEventFlagMaskControl;
    keyCode = kVK_ANSI_R;
    assert(strafe_space_shortcut_state(direction) == StrafeShortcutRemapped);
    assert(!strafe_set_space_shortcut_enabled(direction, false));
    keyCode = code;
    readFails = true;
    assert(strafe_space_shortcut_state(direction) == StrafeShortcutUnavailable);
    assert(!strafe_set_space_shortcut_enabled(direction, false));
    readFails = false;
    assert(strafe_set_space_shortcut_enabled(direction, true));
    assert(writes == 0);
    writeFails = true;
    assert(!strafe_set_space_shortcut_enabled(direction, false));
    assert(enabled && writes == 1);
    writeFails = false;
    assert(strafe_set_space_shortcut_enabled(direction, false));
    assert(strafe_space_shortcut_state(direction) == StrafeShortcutDisabled);
    assert(strafe_set_space_shortcut_enabled(direction, false));
    assert(!enabled && writes == 2);
    assert(strafe_set_space_shortcut_enabled(direction, true));
    assert(enabled && writes == 3);
    writeIgnored = true;
    assert(!strafe_set_space_shortcut_enabled(direction, false));
    assert(enabled && writes == 4);
    writeIgnored = false;
}

int main(void) {
    assert(strafe_space_shortcut_state((StrafeDirection)2) == StrafeShortcutUnavailable);
    assert(!strafe_set_space_shortcut_enabled((StrafeDirection)2, false));
    testDirection(StrafeDirectionLeft, 79, kVK_LeftArrow);
    testDirection(StrafeDirectionRight, 81, kVK_RightArrow);
    puts("PASS: native shortcut IDs, default mappings, remaps, failures and restoration (stubbed)");
}
