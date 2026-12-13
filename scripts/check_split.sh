#!/bin/zsh
# Type-checks each future repo on its own: shared core + one machine's files (docs/PLAN.md task 1).
# Exit 0 only when all three subsets compile. Prints the error count per subset.
set -uo pipefail
src=${0:A:h:h}
slicer_core=~/Music/"Music Production/Hardware/Octatrack Slicer/Sources/Core"
live_loader=${AVOCADO_LIVE_LOADER:-$HOME/github/AvocadoLiveLoader}
work=$(mktemp -d /private/tmp/uim-split.XXXXXX)
cp "$src/MonitorMain.swift" "$work/main.swift"
core=("$work/main.swift" "$src"/Monitor.swift "$src"/MonitorHost.swift "$src"/MonitorMachineRegistry.swift "$src"/MonitorSelfTest.swift "$src"/MIDIClock.swift "$src"/HardwareKeyStyle.swift
  "$src"/HardwareKeys.swift "$src"/MachineBadge.swift "$src"/PanelStyle.swift "$src"/PanelControls.swift "$src"/ElektronLogo.swift "$live_loader/Swift/LiveDeviceLoader.swift")
rytm=("$src"/Rytm*.swift "$src"/Sidecar*.swift "$src"/Tests/RytmKeyboardSelfTest.swift)
octa=("$src"/Octa*.swift "$src"/Tests/OctaMIDILoopbackTest.swift "$src"/Tests/OctaCardKeysSelfTest.swift
  "$slicer_core"/{WAV,Slices,OTFile,Resampler,OctatrackExport,Onsets}.swift)
deluge=("$src"/Deluge*.swift)
failed=0
typecheck() {
  local name=$1; shift
  local log="$work/$name.log"
  xcrun swiftc -typecheck "$@" -target arm64-apple-macosx13.0 -module-cache-path /private/tmp/deluge-swift-cache >"$log" 2>&1
  local code=$? errors=$(grep -c ' error: ' "$log")
  echo "$name: exit $code, $errors errors (log $log)"
  (( code == 0 )) || failed=1
}
typecheck rytm "${core[@]}" "${rytm[@]}" -import-objc-header "$src/RytmBridge.h"
typecheck octa "${core[@]}" "${octa[@]}"
typecheck deluge "${core[@]}" "${deluge[@]}"
exit $failed
