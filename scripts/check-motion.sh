#!/usr/bin/env bash
# Compile the real widget and store against the simulator SDK, then run the check
# on an isolated iPhone. The check flag supplies a private temporary media vault.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
device=""
cleanup() {
    if [[ -n "$device" ]]; then
        xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
        xcrun simctl delete "$device" >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" \
    -D STILLFRAME_SIMULATOR_CHECK Shared/{Media,Store}.swift \
    Widget/StillframeWidget.swift scripts/MotionCheck.swift -o "$work/MotionCheck"
codesign --force --sign - "$work/MotionCheck"

# Reuse the device type of an installed iPhone, preserving all existing devices.
read -r runtime device_type < <(xcrun simctl list devices available --json | python3 -c '
import json, sys
choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime:
        continue
    version = tuple(map(int, runtime.rsplit(".iOS-", 1)[1].split("-")))
    for device in devices:
        kind = device.get("deviceTypeIdentifier", "")
        if version >= (17,) and ".iPhone-" in kind and device.get("isAvailable"):
            choices.append((version, runtime, kind))
if not choices:
    sys.exit("Install an iOS 17+ simulator runtime and create an iPhone in Xcode first.")
print(*max(choices)[1:])
')
device="$(xcrun simctl create "Stillframe motion check $$" "$device_type" "$runtime")"
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
xcrun simctl spawn "$device" "$work/MotionCheck"
