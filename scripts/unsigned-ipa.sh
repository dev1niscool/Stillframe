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
widget="$app/PlugIns/StillframeWidget.appex"
test -x "$app/Stillframe"
test -x "$widget/StillframeWidget"
cmp "$root/Widget/TimerMask-Regular.ttf" "$widget/TimerMask-Regular.ttf"
cmp "$root/Widget/Fishtank-LICENSE.txt" "$widget/Fishtank-LICENSE.txt"
test "$(/usr/libexec/PlistBuddy -c 'Print :UIAppFonts:0' "$widget/Info.plist")" = TimerMask-Regular.ttf
mkdir -p "$work/Payload" "$(dirname "$output")"
ditto "$app" "$work/Payload/Stillframe.app"
ditto -c -k --norsrc --keepParent "$work/Payload" "$work/archive.ipa"
unzip -tq "$work/archive.ipa"
mv "$work/archive.ipa" "$output"
printf 'Created unsigned IPA at %s\n' "$output"
