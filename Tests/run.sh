#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_binary="$(mktemp -t strafe-payload-tests)"
trap 'rm -f "$test_binary"' EXIT
clang -Wall -Wextra -Werror -fsanitize=undefined \
  Tests/IOHIDPayloadTests.c Sources/CStrafe/IOHIDPayload.c Sources/CStrafe/CStrafe.c \
  -I Sources/CStrafe -I Sources/CStrafe/include \
  -framework ApplicationServices -framework CoreGraphics -framework CoreFoundation \
  -o "$test_binary"
"$test_binary"

clang -Wall -Wextra -Werror -fsanitize=undefined \
  -DCGSIsSymbolicHotKeyEnabled=testShortcutEnabled \
  -DCGSGetSymbolicHotKeyValue=testGetShortcut \
  -DCGSSetSymbolicHotKeyEnabled=testSetShortcut \
  Tests/SpaceShortcutTests.c Sources/CStrafe/SpaceShortcuts.c \
  -I Sources/CStrafe/include -framework ApplicationServices -framework CoreGraphics \
  -o "$test_binary"
"$test_binary"
