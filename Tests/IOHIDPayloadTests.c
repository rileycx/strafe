#include "IOHIDPayload.h"
#include "CStrafe.h"
#include <assert.h>
#include <float.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static CGEventRef postedEvents[6];
static unsigned postedCount;
static CFArrayRef overlayWindows;

// Exercise both orientations on one machine without changing system settings.
// In particular, do not ask the production function for the expected sign (#17).
static CFPropertyListRef naturalScrolling;
CFPropertyListRef CFPreferencesCopyAppValue(CFStringRef key, CFStringRef applicationID) {
    assert(CFEqual(key, CFSTR("com.apple.swipescrolldirection")));
    assert(CFEqual(applicationID, kCFPreferencesAnyApplication));
    return naturalScrolling ? CFRetain(naturalScrolling) : NULL;
}

// Supply window metadata so overlay tests do not depend on the live desktop.
CFArrayRef CGWindowListCopyWindowInfo(CGWindowListOption options, CGWindowID relativeToWindow) {
    assert(options == (kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements));
    assert(relativeToWindow == kCGNullWindowID);
    return overlayWindows ? (CFArrayRef)CFRetain(overlayWindows) : NULL;
}

typedef struct { CFStringRef owner; int layer; } TestWindow;

static void check_windows(const TestWindow *items, size_t count, bool expected) {
    CFMutableArrayRef windows = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    assert(windows);
    for (size_t i = 0; i < count; i++) {
        CFNumberRef layer = CFNumberCreate(NULL, kCFNumberIntType, &items[i].layer);
        const void *keys[] = {kCGWindowOwnerName, kCGWindowLayer};
        const void *values[] = {items[i].owner, layer};
        CFDictionaryRef window = CFDictionaryCreate(NULL, keys, values, 2,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFArrayAppendValue(windows, window);
        CFRelease(window);
        CFRelease(layer);
    }
    overlayWindows = windows;
    assert(strafe_is_expose_active() == expected);
    overlayWindows = NULL;
    CFRelease(windows);
}

static void check_overlay(CFStringRef owner, const int *layers, size_t count, bool expected) {
    TestWindow items[8];
    assert(count <= 8);
    for (size_t i = 0; i < count; i++) { items[i] = (TestWindow){owner, layers[i]}; }
    check_windows(items, count, expected);
}

static void check_overlay_detection(void) {
    assert(!strafe_is_expose_active()); // Window enumeration unavailable.
    check_overlay(CFSTR("Dock"), NULL, 0, false);
    check_overlay(CFSTR("Dock"), (int[]){18}, 1, false);
    check_overlay(CFSTR("Dock"), (int[]){18, 18, 20}, 3, true);
    check_overlay(CFSTR("Dock"), (int[]){18, 20, 20}, 3, true);
    check_overlay(CFSTR("Finder"), (int[]){18, 20}, 2, false);
    check_overlay(CFSTR("Finder"), (int[]){20}, 1, false);
    check_overlay(CFSTR("Dock"), (int[]){0, 19, 21}, 3, false);
    bool modern = false;
    if (__builtin_available(macOS 27.0, *)) { modern = true; }
    // macOS 27: the visible Dock bar is a lone layer-20 Dock window (#22).
    check_overlay(CFSTR("Dock"), (int[]){20}, 1, false);
    // macOS 27 Mission Control: the same Dock window plus WindowManager windows.
    check_windows((TestWindow[]){
        {CFSTR("Dock"), 20}, {CFSTR("WindowManager"), 14}, {CFSTR("WindowManager"), 15}
    }, 3, modern);
    // WindowManager windows alone (no Dock overlay) are not Mission Control.
    check_windows((TestWindow[]){{CFSTR("WindowManager"), 14}}, 1, false);
}

// Override the framework entry point in this test executable. Exercise the
// real synthesizer without sending input to the user's desktop.
void CGEventPost(CGEventTapLocation location, CGEventRef event) {
    assert(location == kCGSessionEventTap);
    assert(postedCount < 6);
    postedEvents[postedCount++] = (CGEventRef)CFRetain(event);
}

static void check_instant_switch(StrafeDirection direction, bool natural) {
    postedCount = 0;
    assert(strafe_post_switch_gesture(direction, 2000));
    bool augmented = strafe_uses_iohid_payload();
    assert(postedCount == (augmented ? 6 : 3));
    const int phases[] = {1, 2, 4};
    double sign = direction == StrafeDirectionRight ? 1 : -1;
    if (augmented && natural) sign = -sign;
    for (unsigned i = 0; i < 3; i++) {
        CGEventRef event = postedEvents[i * (augmented ? 2 : 1)];
        assert(CGEventGetType(event) == 30);
        assert(CGEventGetIntegerValueField(event, 132) == phases[i]);
        double progress = CGEventGetDoubleValueField(event, 124);
        assert(progress * sign > 0);
        assert(fabs(progress) <= 1e-4);
        if (augmented) {
            assert(CGEventGetDoubleValueField(event, 129) == (i == 2 ? sign * 2000 : 0));
            assert(CGEventGetType(postedEvents[i * 2 + 1]) == 29);
        }
    }
    for (unsigned i = 0; i < postedCount; i++) CFRelease(postedEvents[i]);
}

static uint32_t read32(const uint8_t *bytes) {
    uint32_t value;
    memcpy(&value, bytes, sizeof(value));
    return value;
}

// Locate the field-4205 payload in a serialized event; returns its size or 0.
static size_t find_payload(CGEventRef event, uint8_t *copy, size_t capacity) {
    CFDataRef data = CGEventCreateData(NULL, event);
    assert(data);
    const uint8_t *bytes = CFDataGetBytePtr(data);
    size_t length = (size_t)CFDataGetLength(data);
    size_t found = 0;
    for (size_t offset = 4; offset + 4 <= length && !found; offset++) {
        size_t size = ((size_t)bytes[offset] << 8) | bytes[offset + 1];
        unsigned field = ((unsigned)bytes[offset + 2] << 8) | bytes[offset + 3];
        if (field == 4205 && (size == 68 || size == 96) && offset + 4 + size <= length) {
            assert(size <= capacity);
            memcpy(copy, bytes + offset + 4, size);
            found = size;
        }
    }
    CFRelease(data);
    return found;
}

// A dock swipe carrying the macOS 27 payload, as a real one does there.
static CGEventRef real_like_event(int phase, double progress, double velocity) {
    CGEventRef event = CGEventCreate(NULL);
    assert(event);
    CGEventSetType(event, (CGEventType)30);
    CGEventSetIntegerValueField(event, 110, 23);
    CGEventSetIntegerValueField(event, 123, 1);
    CGEventSetIntegerValueField(event, 132, phase);
    CGEventSetDoubleValueField(event, 124, progress);
    CGEventSetDoubleValueField(event, 129, velocity);
    CGEventRef augmented = strafe_create_augmented_event(event);
    CFRelease(event);
    assert(augmented);
    return augmented;
}

// Parse the reserialized event to check that CoreGraphics accepted the payload,
// including its packed record offsets. No event is posted by these tests.
static void check_payload(int phase, double progress, double velocity,
                          int32_t expectedProgress, int32_t expectedVelocity) {
    CGEventRef augmented = real_like_event(phase, progress, velocity);
    assert(CGEventGetType(augmented) == 30);
    assert(CGEventGetIntegerValueField(augmented, 132) == phase);
    uint8_t payload[96];
    bool hasVelocity = velocity != 0 || phase == 4 || phase == 8;
    assert(find_payload(augmented, payload, sizeof(payload)) == (hasVelocity ? 96 : 68));
    assert(read32(payload + 24) == (hasVelocity ? 2 : 1));
    assert(read32(payload + 28) == 40);
    assert(read32(payload + 32) == 23);
    assert(read32(payload + 36) == (uint32_t)phase << 24);
    assert(payload[60] == 1 && payload[62] == 3);
    assert((int32_t)read32(payload + 64) == expectedProgress);
    if (hasVelocity) {
        assert(read32(payload + 68) == 28);
        assert(read32(payload + 72) == 9);
        assert(payload[80] == 1);
        assert((int32_t)read32(payload + 84) == expectedVelocity);
    }
    CFRelease(augmented);
}

// Follow-finger: the release velocity is replaced inside the payload (in the
// payload's own orientation), an absent velocity child is added, and
// everything else is left as it was.
static void check_release_patch(bool natural) {
    uint8_t before[96], after[96];
    int32_t sign = (strafe_uses_iohid_payload() && natural) ? -1 : 1;

    CGEventRef ended = real_like_event(4, 0.4, 3);
    assert(find_payload(ended, before, sizeof(before)) == 96);
    CGEventRef patched = strafe_copy_with_release_velocity(ended, 130);
    assert(patched && patched != ended);
    assert(find_payload(patched, after, sizeof(after)) == 96);
    assert((int32_t)read32(after + 84) == sign * 130 * 65536);
    assert(memcmp(before, after, 84) == 0);
    assert(CGEventGetIntegerValueField(patched, 132) == 4);
    assert(CGEventGetDoubleValueField(patched, 129) == 130);
    assert(CGEventGetDoubleValueField(ended, 129) == 3);
    CFRelease(patched);

    // The synthetic switch has already committed. Forwarding the original
    // payload velocity would let the real release override the chosen speed.
    CGEventRef cleared = strafe_copy_without_swipe_motion(ended);
    assert(cleared && find_payload(cleared, after, sizeof(after)) == 96);
    assert(strafe_event_swipe_progress(cleared) == 0);
    assert(strafe_event_swipe_velocity_x(cleared) == 0);
    assert(strafe_event_gesture_phase(cleared) == 4);
    assert(read32(after + 64) == 0 && read32(after + 84) == 0 && read32(after + 88) == 0);
    memset(before + 64, 0, 4);
    memset(before + 84, 0, 8);
    assert(memcmp(before, after, 96) == 0);
    assert(strafe_event_swipe_velocity_x(ended) == 3);
    CFRelease(cleared);
    CFRelease(ended);

    CGEventRef bare = real_like_event(2, -0.3, 0);
    assert(find_payload(bare, before, sizeof(before)) == 68);
    patched = strafe_copy_with_release_velocity(bare, -130);
    assert(patched && find_payload(patched, after, sizeof(after)) == 96);
    assert(read32(after + 24) == 2);
    assert(memcmp(before + 28, after + 28, 40) == 0);
    assert(read32(after + 68) == 28 && read32(after + 72) == 9 && after[80] == 1);
    assert((int32_t)read32(after + 84) == sign * -130 * 65536);
    CFRelease(patched);
    CFRelease(bare);

    // Before macOS 27 there is no payload; the field alone carries it.
    CGEventRef plain = CGEventCreate(NULL);
    CGEventSetType(plain, (CGEventType)30);
    patched = strafe_copy_with_release_velocity(plain, 130);
    assert(patched && find_payload(patched, after, sizeof(after)) == 0);
    assert(CGEventGetDoubleValueField(patched, 129) == 130);
    CFRelease(patched);
    assert(strafe_copy_without_swipe_motion(plain) == NULL);
    CFRelease(plain);
    assert(strafe_copy_with_release_velocity(NULL, 130) == NULL);
}

// Never deserialize malformed data through CoreGraphics. Exercise the private
// in-memory parser and check that failed edits leave the input byte-for-byte intact.
static void check_malformed_release(void) {
    CGEventRef event = real_like_event(4, 0.4, 3);
    uint8_t bytes[104] = {0, 0, 0, 2, 0, 96, 0x10, 0x6d};
    assert(find_payload(event, bytes + 8, 96) == 96);
    CFRelease(event);
    CFMutableDataRef data = CFDataCreateMutable(NULL, 0);
    assert(data);
    for (size_t i = 0; i < sizeof(bytes); i++) {
        CFDataSetLength(data, 0);
        CFDataAppendBytes(data, bytes, (CFIndex)i);
        assert(!strafe_update_payload_motion(data, 20, false));
        assert(CFDataGetLength(data) == (CFIndex)i);
        assert(!i || memcmp(CFDataGetBytePtr(data), bytes, i) == 0);
    }
    const struct { size_t offset; uint8_t value; } mutations[] = {
        {3, 3}, {7, 0}, {8 + 20, 120}, {8 + 24, 65}, {8 + 28, 16},
        {8 + 32, 0}, {8 + 68, 26}, {8 + 68, 100}
    };
    for (size_t i = 0; i < sizeof(mutations) / sizeof(mutations[0]); i++) {
        size_t offset = mutations[i].offset;
        uint8_t saved = bytes[offset];
        bytes[offset] = mutations[i].value;
        CFDataSetLength(data, 0);
        CFDataAppendBytes(data, bytes, sizeof(bytes));
        assert(!strafe_update_payload_motion(data, 20, false));
        assert(CFDataGetLength(data) == sizeof(bytes));
        assert(memcmp(CFDataGetBytePtr(data), bytes, sizeof(bytes)) == 0);
        bytes[offset] = saved;
    }
    CFDataSetLength(data, 0);
    CFDataAppendBytes(data, bytes, sizeof(bytes));
    assert(!strafe_update_payload_motion(data, NAN, false));
    assert(strafe_update_payload_motion(data, 20, false));
    assert(read32(CFDataGetBytePtr(data) + 8 + 84) == 20 * 65536);
    CFRelease(data);
}

int main(void) {
    assert(strafe_create_augmented_event(NULL) == NULL);
    check_payload(1, -1, 0, -65536, 0);
    check_payload(2, 0.35, 130, (int32_t)(0.35 * 65536), 130 * 65536);
    check_payload(4, -1, -2000, -65536, -2000 * 65536);
    check_payload(1, -1e-4, 0, -6, 0);
    check_payload(4, 1e-4, 2000, 6, 2000 * 65536);
    check_payload(4, 0, 0, 0, 0);
    check_payload(8, 0, 0, 0, 0);
    check_payload(2, FLT_TRUE_MIN, 0, 1, 0);
    check_payload(2, -FLT_TRUE_MIN, 0, -1, 0);
    check_payload(4, INFINITY, 1e30, 0, INT32_MAX);
    check_payload(4, NAN, -1e30, 0, INT32_MIN);
    assert(strafe_event_moves_right(1));
    assert(!strafe_event_moves_right(-1));
    assert(!strafe_event_moves_right(0));
    assert(strafe_tap_event_mask() == ((1ULL << 29) | (1ULL << 30)));
    // A missing setting means on. Also exercise a live off/on change, and
    // both Boolean and numeric representations of the system preference.
    int zero = 0;
    CFNumberRef off = CFNumberCreate(NULL, kCFNumberIntType, &zero);
    const struct { CFPropertyListRef value; bool enabled; } settings[] = {
        {NULL, true}, {kCFBooleanFalse, false}, {kCFBooleanTrue, true},
        {off, false}, {kCFBooleanTrue, true}
    };
    for (unsigned i = 0; i < sizeof(settings) / sizeof(settings[0]); i++) {
        naturalScrolling = settings[i].value;
        const bool natural = settings[i].enabled;
        assert(strafe_posted_sign_reversed() == (strafe_uses_iohid_payload() && natural));
        check_instant_switch(StrafeDirectionRight, natural);
        check_instant_switch(StrafeDirectionLeft, natural);
        check_release_patch(natural);
    }
    naturalScrolling = NULL;
    CFRelease(off);
    check_overlay_detection();
    check_malformed_release();
    puts("IOHID payload, direction, and overlay tests passed (no events posted)");
}
