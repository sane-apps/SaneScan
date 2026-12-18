#!/usr/bin/env bash
# Photographs every SaneScan screen on the smallest iPhone, iPhone 17 Pro Max and 13-inch iPad. Look at every picture before a release.
# Run on the Mini: sane-sim-run --book 60 sanescan-tour -- scripts/screen_tour.sh OUTPUT_DIR [device name ...]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
out="${1:?usage: screen_tour.sh OUTPUT_DIR [device ...]}"
shift
small="SaneScan Tour Small iPhone"
derived="build/ScreenTourDerivedData"
if [[ $# -gt 0 ]]; then devices=("$@"); else devices=("$small" "iPhone 17 Pro Max" "iPad Pro 13-inch (M5)"); fi

trap 'xcrun simctl delete "$small" >/dev/null 2>&1 || true' EXIT
xcrun simctl delete "$small" >/dev/null 2>&1 || true
runtime="$(xcrun simctl list runtimes available | awk '/^iOS/ {print $NF}' | tail -1)"
for type in iPhone-SE-2nd-generation iPhone-SE-3rd-generation iPhone-12-mini iPhone-13-mini iPhone-16e iPhone-17e; do
  if xcrun simctl create "$small" "com.apple.CoreSimulator.SimDeviceType.${type}" "$runtime" >/dev/null 2>&1; then
    echo "smallest iPhone on $runtime: $type"
    break
  fi
done

xcodegen generate --quiet
nice -n 10 xcodebuild build-for-testing -quiet -project SaneScan.xcodeproj -scheme SaneScan \
  -destination "generic/platform=iOS Simulator" -derivedDataPath "$derived" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=

status=0
for device in "${devices[@]}"; do
  echo "== $device"
  TEST_RUNNER_SANESCAN_TOUR_DIR="$out/${device// /-}" nice -n 10 xcodebuild test-without-building \
    -project SaneScan.xcodeproj -scheme SaneScan -destination "platform=iOS Simulator,name=$device" \
    -derivedDataPath "$derived" -only-testing:SaneScanUITests/ScreenTourUITests 2>&1 |
    grep -E "error:|Test Case.*(passed|failed|skipped)|Executed" || true
  [[ "${PIPESTATUS[0]}" -eq 0 ]] || status=1
  xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
done
find "$out" -name '*.png' | sort
exit "$status"
