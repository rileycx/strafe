#ifndef STRAFE_IOHID_PAYLOAD_H
#define STRAFE_IOHID_PAYLOAD_H
#include <ApplicationServices/ApplicationServices.h>

// Returns a new event with the macOS 27 IOHID payload, or NULL on failure.
// The input is borrowed; the caller owns the returned event.
CGEventRef strafe_create_augmented_event(CGEventRef event);

// Edit a serialized event in memory. Unknown or malformed layouts are left intact.
bool strafe_update_payload_motion(CFMutableDataRef data, double velocity, bool clear);

// Copy a real dock swipe with an updated field-4205 payload. Either set its
// horizontal velocity in the payload's orientation or clear all slide motion.
// Returns NULL for a missing or unrecognized payload. Caller owns the result.
CGEventRef strafe_create_event_with_payload_motion(CGEventRef event, double velocity, bool clear);
#endif
