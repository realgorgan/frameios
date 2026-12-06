#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v xtool >/dev/null || { echo 'Install xtool: https://xtool.sh'; exit 1; }
swift test
xtool dev build --configuration release --ipa
echo 'Unsigned iPhone package: xtool/Frame.ipa'
