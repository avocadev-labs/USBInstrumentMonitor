#!/bin/zsh
# Local gate: build, self-test, and the per-machine split typecheck (docs/PLAN.md task 1e).
# Honours AVOCADO_LIVE_LOADER (path to an AvocadoLiveLoader checkout), like build.sh. Exit 0 only when all pass.
set -uo pipefail
root=${0:A:h:h}
binary=/private/tmp/DelugeUSBMonitor-mixer
failed=0
log=""
step() {
  local name=$1; shift
  log=$(mktemp /private/tmp/uim-check.XXXXXX)
  "$@" >"$log" 2>&1
  local code=$?
  echo "$name: exit $code (log $log)"
  (( code == 0 )) || { failed=1; grep -E 'error|FAIL|Fatal' "$log" | tail -n 20 }
  return $code
}
cd "$root"
if step build ./build.sh; then
  step self-test "$binary" --self-test && echo "self-test: $(grep -c '^PASS' "$log") PASS"
fi
step check_split ./scripts/check_split.sh
exit $failed
