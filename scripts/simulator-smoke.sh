#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build-logs
DEVICE_ID=$(xcrun simctl list devices available --json | python3 -c 'import json,sys; d=json.load(sys.stdin); phones=[x for v in d["devices"].values() for x in v if "iPhone" in x["name"] and x.get("isAvailable")]; assert phones, "No iPhone simulator installed"; print(phones[0]["udid"])')
STATE=$(xcrun simctl list devices --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(x["state"] for v in d["devices"].values() for x in v if x["udid"]==sys.argv[1]))' "$DEVICE_ID")
if [[ "$STATE" != Booted ]]; then xcrun simctl boot "$DEVICE_ID"; fi
xcrun simctl bootstatus "$DEVICE_ID" -b
xcrun simctl install "$DEVICE_ID" xtool/Frame.app
xcrun simctl launch "$DEVICE_ID" au.com.jordanlindsay.frame | tee build-logs/launch.txt
sleep 3
xcrun simctl spawn "$DEVICE_ID" launchctl list | grep -F au.com.jordanlindsay.frame
xcrun simctl io "$DEVICE_ID" screenshot build-logs/launch.png
