#!/bin/bash
set -xeuo pipefail
cd "$(dirname "$0")"
mkdir -p build/previews
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for r,ds in sorted(json.load(sys.stdin)["devices"].items(),key=lambda x: ("iOS-18-" not in x[0],x[0])) if ".iOS-" in r for d in ds if d["name"].startswith("iPhone") and "SE" not in d["name"]))')
xcrun simctl boot "$device" || true
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" build/Build/Products/Debug-iphonesimulator/GramDrive.app
bundle=app.goji.gramdrive
xcrun simctl privacy "$device" grant photos "$bundle"

for entry in welcome:-1 collections:2 photos:0 files:3 search:1 dark:2; do
    name=${entry%:*}
    tab=${entry#*:}
    if [[ "$name" == photos ]]; then xcrun simctl privacy "$device" grant photos "$bundle"; fi
    if [[ "$name" == dark ]]; then xcrun simctl ui "$device" appearance dark; fi
    SIMCTL_CHILD_GRAM_PREVIEW_TAB="$tab" xcrun simctl launch --terminate-running-process "$device" "$bundle" -AppleLanguages '(ru)' -AppleLocale ru_RU
    sleep 10
    xcrun simctl io "$device" screenshot "build/previews/$name.png"
done
