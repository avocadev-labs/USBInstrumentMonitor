#!/bin/zsh
# Local gate: build, self-test, and the per-machine split typecheck (docs/PLAN.md task 1e).
# Honours AVOCADO_LIVE_LOADER (path to an AvocadoLiveLoader checkout), like build.sh. Exit 0 only when all pass.
set -uo pipefail
root=${0:A:h:h}
binary=/private/tmp/DelugeUSBMonitor-mixer
failed=0
expected_pass=69  # self-tests registered across all machines; fewer = a dropped registration
log=""
logs=()
trap 'rm -f "${logs[@]}"' EXIT
step() {
  local name=$1; shift
  log=$(mktemp /private/tmp/uim-check.XXXXXX); logs+=("$log")
  "$@" >"$log" 2>&1
  local code=$?
  echo "$name: exit $code"
  (( code == 0 )) || { failed=1; grep -E 'error|FAIL|Fatal' "$log" | tail -n 20 }
  return $code
}
cd "$root"
if step build ./build.sh; then
  if step self-test "$binary" --self-test; then
    passes=$(grep -c '^PASS' "$log")
    echo "self-test: $passes PASS (expected $expected_pass)"
    (( passes >= expected_pass )) || failed=1
  fi
fi
step check_split ./scripts/check_split.sh
exit $failed
