#!/bin/zsh
# SaneScan's own checks for one App Store submission: the customer click-through on three fresh simulators, then the receipt.
# The nightly store release starts it from the clean checkout it is about to submit. It needs the Mini and takes about 40 minutes.
#
# Usage: zsh scripts/release/run.sh outputs/release-1.0.2
set -u
setopt pipe_fail
repo="${0:A:h:h:h}"; cd "$repo" || exit 1
R=${1:?release folder, for example outputs/release-1.0.2}; mkdir -p "$R"
export PATH="$HOME/.local/bin:/opt/homebrew/opt/ruby/bin:/opt/homebrew/bin:$PATH"
main="$HOME/SaneApps/apps/SaneScan"  # the simulator tool starts only here. The click-through itself runs in this checkout
tool="$HOME/SaneApps/infra/SaneProcess/scripts/mini/mini_test_scratch.py"
export RT="$(xcrun simctl list runtimes available | awk '/^iOS/ {print $NF}' | tail -1)" SANE_HEAVY_LOCK_WAIT=1800 APP_REPO="$repo"
say(){ echo "[$(date '+%I:%M:%S %p')] $*" | tee -a "$R/checks.log"; }

# The record that someone looked at every store picture and that Apple has them. The receipt step compares it with the pictures.
record=outputs/customer-ui/app-store-screenshot-review.json
if [[ ! -s $record ]]; then
  mkdir -p "${record:h}"
  cp "$main/$record" "$record" || { say "EXIT FAIL no record of the store pictures"; exit 1; }
fi

child='cd "$APP_REPO" || exit 1
for i in $(seq 1 24); do sleep 5; [ "$(ps -A -o %cpu= | awk "{s+=\$1} END {print int(s)}")" -lt 250 ] && break; done
exec ruby scripts/customer_ui_action_sweep.rb $SWEEP_ARGS'
slot='exec /usr/bin/python3 -IB "$TOOL" --fresh-simulator SaneScan "$RT" "$KIND" ${1:+--copy-reviewed "$1"} -- /bin/bash -c "$2"'
export TOOL="$tool"
proofs=()
for k in iPhone-SE-3rd-generation iPhone-17-Pro-Max iPad-Pro-13-inch-M5-12GB; do
  export KIND="com.apple.CoreSimulator.SimDeviceType.$k" SWEEP_ARGS="--capture-device"
  (( ${#proofs} == 2 )) && SWEEP_ARGS="--with-device-proofs $proofs"  # the last one also checks all three and writes the receipt
  folder=""
  for try in 1 2; do
    fixture="$(cd "$main" && /usr/bin/python3 -IB "$tool" --inspect-fixture SaneScan "$RT" "$KIND" 2>/dev/null)" || fixture=""
    log="$R/sweep-$k-$try.log"
    (cd "$main" && sane-sim-run --book 40 sanescan-sweep -- /bin/bash -c "$slot" _ "$fixture" "$child") </dev/null >"$log" 2>&1; rc=$?
    say "$k try $try rc=$rc $(grep -E 'Captured|passed:|failed:|stopping' "$log" | tail -1 | cut -c1-200)"
    folder="$(sed -n 's/^Captured .* at \(outputs\/customer-ui\/sweep-[^ ]*[^. ]\)\.*$/\1/p' "$log" | tail -1)"
    [[ $rc -eq 0 && -d "$folder" ]] && break
    folder=""
  done
  [[ -n "$folder" ]] || { say "EXIT FAIL $k"; exit 1; }
  proofs+=("$folder")
done
say "EXIT OK"
