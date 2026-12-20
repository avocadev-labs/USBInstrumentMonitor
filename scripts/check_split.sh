#!/bin/zsh
# Type-checks each future repo on its own: shared core + one machine's files (docs/PLAN.md task 1).
# Also checks the AvocadoRytm plug-in subset (cmake file set) without the known-broken bridge (#21).
# Exit 0 when the three machine subsets and the plug-in subset compile.
set -uo pipefail
src=${0:A:h:h}
slicer_core=${OCTA_SLICER_CORE:-$HOME/Music/"Music Production/Hardware/Octatrack Slicer/Sources/Core"}
live_loader=${AVOCADO_LIVE_LOADER:-$HOME/github/AvocadoLiveLoader}
work=$(mktemp -d /private/tmp/uim-split.XXXXXX)
trap 'rm -rf "$work"' EXIT
cp "$src/MonitorMain.swift" "$work/main.swift"
core=("$work/main.swift" "$src"/Monitor.swift "$src"/MonitorHost.swift "$src"/MonitorMachineRegistry.swift "$src"/MonitorSelfTest.swift "$src"/MonitorOpenOnConnect.swift "$src"/MIDIClock.swift "$src"/MidihubStatus.swift "$src"/HardwareKeyStyle.swift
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
  echo "$name: exit $code, $errors errors"
  (( code == 0 )) || { failed=1; grep ' error: ' "$log" | head -n 10 }
}
typecheck rytm "${core[@]}" "${rytm[@]}" -import-objc-header "$src/RytmBridge.h"
typecheck octa "${core[@]}" "${octa[@]}"
typecheck deluge "${core[@]}" "${deluge[@]}"
# Plug-in subset = exactly the AvocadoRytm cmake file set (cmake/RytmPanelLibrary.cmake): top-level *.swift
# minus MonitorMain.swift, plus the slicer core and AvocadoRytm's Swift/AvocadoRytmBridge.swift.
# The bridge has known errors (issue #21) and, when present, swiftc reports only those and hides the rest.
# So: (a) the set without the bridge must typecheck cleanly (gate); (b) the full set is report-only.
# (a) adds LiveDeviceLoader.swift, which the cmake also lacks (Monitor.swift needs LiveDeviceMenu; #21).
rytm_plugin=${AVOCADO_RYTM:-$HOME/github/AvocadoRytm}
plugin=("$src"/*.swift)
plugin=("${(@)plugin:#*/MonitorMain.swift}" "$slicer_core"/{WAV,Slices,OTFile,Resampler,OctatrackExport,Onsets}.swift)
typecheck plugin "${plugin[@]}" "$live_loader/Swift/LiveDeviceLoader.swift" -import-objc-header "$src/RytmBridge.h"
xcrun swiftc -typecheck "${plugin[@]}" "$rytm_plugin/Swift/AvocadoRytmBridge.swift" -import-objc-header "$src/RytmBridge.h" \
  -target arm64-apple-macosx13.0 -module-cache-path /private/tmp/deluge-swift-cache >"$work/bridge.log" 2>&1
grep -E '^/.*: error: ' "$work/bridge.log" | sort -u | sed 's/^/  known pre-existing plug-in error (see #21): /'
exit $failed
