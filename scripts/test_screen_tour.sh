#!/usr/bin/env bash
# Exercise the real tour runner without Xcode or a simulator.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/sanescan-test.XXXXXX")
trap 'find "$work" -depth -delete' EXIT

xcrun() { echo 'iOS fixture'; }
xcodegen() { :; }
nice() {
  [[ "$4" == test-without-building ]] || return 0
  for shot in "${expected[@]}" 07b-library-landscape-scrolled; do
    if [[ "$mode" == missing && "$shot" == 10-share-sheet ]]; then continue; fi
    echo fixture >"$TEST_RUNNER_SANESCAN_TOUR_DIR/$shot.png"
  done
  if [[ "$mode" == failure ]]; then
    echo 'Test Case example failed'
    return 65
  fi
}

check() {
  local mode=$1 destination=$2 want=$3 actual=0
  (source scripts/screen_tour.sh "$work/$destination" "Fixture Phone") >"$work/$mode.log" 2>&1 || actual=$?
  echo "$mode returned $actual (expected $want)"
  [[ "$actual" == "$want" ]]
}
check failure failed 65
check missing partial 1
check complete fresh 0
check stale fresh 1
