#!/usr/bin/env bash
# Photographs every SaneScan screen on the smallest iPhone, iPhone 17 Pro Max and 13-inch iPad. Look at every picture before a release.
# Run on the Mini: sane-sim-run --book 60 sanescan-tour -- scripts/screen_tour.sh OUTPUT_DIR [device name ...]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
out="${1:?usage: screen_tour.sh OUTPUT_DIR [device ...]}"
shift
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"
expected=(01-empty-library 02-empty-library-landscape 03-photo-picker 04-library 05-library-scrolled
          06-row-menu 07-library-landscape 08-detail 09-detail-text 10-share-sheet
          11-library-large-text 12-detail-large-text 13-empty-large-text)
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

settle() {
  local busy=0
  for _ in $(seq 1 24); do
    sleep 5
    busy="$(ps -A -o %cpu= | awk '{sum += $1} END {print int(sum)}')"
    if (( busy < 250 )); then break; fi
  done
  echo "settled at ${busy}% CPU"
}

status=0
for device in "${devices[@]}"; do
  echo "== $device"
  dir="$out/${device// /-}"
  # Never mix previous photos with a partial or skipped run.
  mkdir "$dir" || exit 1
  # The build and a first start each keep every core busy for about a minute. Let one settle before the next adds to it.
  settle
  xcrun simctl boot "$device" 2>/dev/null || true
  xcrun simctl bootstatus "$device" >/dev/null 2>&1 || true
  settle
  rc=0
  TEST_RUNNER_SANESCAN_TOUR_DIR="$dir" nice -n 10 xcodebuild test-without-building \
    -project SaneScan.xcodeproj -scheme SaneScan -destination "platform=iOS Simulator,name=$device" \
    -derivedDataPath "$derived" -only-testing:SaneScanUITests/ScreenTourUITests >"$dir/test.log" 2>&1 || rc=$?
  grep -E "error:|Test Case.*(passed|failed|skipped)|Executed" "$dir/test.log" || true
  echo "$rc" >"$dir/xcodebuild.rc"
  shots=("${expected[@]}")
  [[ "$device" == iPad* ]] || shots+=(07b-library-landscape-scrolled)
  for shot in "${shots[@]}"; do
    if [[ ! -s "$dir/$shot.png" ]]; then
      echo "Missing screenshot: $dir/$shot.png" >&2
      if (( rc == 0 )); then rc=1; fi
    fi
  done
  echo "$rc" >"$dir/tour.rc"
  if (( rc != 0 )); then status=$rc; fi
  xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
done
find "$out" -name '*.png' | sort
exit "$status"
