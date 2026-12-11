#!/usr/bin/env bash
set -euo pipefail
app="${1:?Simulator app path required}"
device="$(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices=json.load(sys.stdin)["devices"]
candidates=[d for runtime, values in sorted(devices.items(), reverse=True) if "SimRuntime.iOS" in runtime for d in values if d["name"].startswith("iPhone")]
if candidates:
 print(next((d for d in candidates if "e" == d["name"][-1] or "mini" in d["name"].lower()), candidates[0])["udid"])
')"
[[ -n "$device" ]]
xcrun simctl boot "$device" || true
trap 'xcrun simctl shutdown "$device" || true' EXIT
xcrun simctl bootstatus "$device" -b
xcrun simctl status_bar "$device" override --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState discharging --batteryLevel 100 || true
xcrun simctl install "$device" "$app"
xcrun simctl ui "$device" appearance dark
xcrun simctl launch "$device" com.eekrob.eekrdnevnik -active.mode demo -preview.theme Midnight
mkdir -p out/screenshots
sleep 2
xcrun simctl io "$device" screenshot out/screenshots/iOS-dashboard.png
xcrun simctl launch --terminate-running-process "$device" com.eekrob.eekrdnevnik -active.mode demo -preview.route schedule -preview.theme Snow
sleep 2
xcrun simctl io "$device" screenshot out/screenshots/iOS-schedule.png
test -s out/screenshots/iOS-dashboard.png
test -s out/screenshots/iOS-schedule.png

xcrun simctl launch --terminate-running-process "$device" com.eekrob.eekrdnevnik -active.mode demo -preview.route journal -preview.theme Midnight
sleep 3
xcrun simctl io "$device" screenshot out/screenshots/iOS-journal.png
test -s out/screenshots/iOS-journal.png
