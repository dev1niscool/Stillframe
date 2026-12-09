#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$root/build/Stillframe-unsigned.ipa}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

xcodebuild -project "$root/Stillframe.xcodeproj" -scheme Stillframe \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/DerivedData" CODE_SIGNING_ALLOWED=NO build

app="$work/DerivedData/Build/Products/Release-iphoneos/Stillframe.app"
test -x "$app/Stillframe"
test -x "$app/PlugIns/StillframeWidget.appex/StillframeWidget"
mkdir -p "$work/Payload" "$(dirname "$output")"
ditto "$app" "$work/Payload/Stillframe.app"
ditto -c -k --norsrc --keepParent "$work/Payload" "$work/archive.ipa"
unzip -tq "$work/archive.ipa"
mv "$work/archive.ipa" "$output"
printf 'Created unsigned IPA at %s\n' "$output"
