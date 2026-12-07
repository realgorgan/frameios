#!/usr/bin/env bash
set -euo pipefail
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for runtime,devices in json.load(sys.stdin)["devices"].items() if "iOS-27" in runtime for d in devices if "iPhone" in d["name"] and d["isAvailable"]))')
xcodebuild -scheme Frame -project Frame.xcodeproj -configuration Debug -destination "id=$device" -derivedDataPath build-sim -parallel-testing-enabled NO test
