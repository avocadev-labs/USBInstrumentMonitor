#!/bin/zsh
# Type-checks each future repo on its own: shared core + one machine's files (docs/PLAN.md task 1).
# Also checks the AvocadoRytm plug-in subset (cmake file set); only errors naming Tests/ symbols fail it.
# Exit 0 when the three machine subsets compile and the plug-in has no new errors.
set -uo pipefail
src=${0:A:h:h}
slicer_core=${OCTA_SLICER_CORE:-$HOME/Music/"Music Production/Hardware/Octatrack Slicer/Sources/Core"}
live_loader=${AVOCADO_LIVE_LOADER:-$HOME/github/AvocadoLiveLoader}
work=$(mktemp -d /private/tmp/uim-split.XXXXXX)
trap 'rm -rf "$work"' EXIT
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
  echo "$name: exit $code, $errors errors"
  (( code == 0 )) || { failed=1; grep ' error: ' "$log" | head -n 10 }
}
typecheck rytm "${core[@]}" "${rytm[@]}" -import-objc-header "$src/RytmBridge.h"
typecheck octa "${core[@]}" "${octa[@]}"
typecheck deluge "${core[@]}" "${deluge[@]}"
# Plug-in subset = exactly the AvocadoRytm cmake file set (cmake/RytmPanelLibrary.cmake): top-level *.swift
# minus MonitorMain.swift, the slicer core, and AvocadoRytm's Swift/AvocadoRytmBridge.swift.
# The plug-in is already broken on main (issue #21), so only errors naming a symbol defined under Tests/
# (the regression this split could cause) fail the gate; the rest are printed as known.
rytm_plugin=${AVOCADO_RYTM:-$HOME/github/AvocadoRytm}
plugin=("$src"/*.swift)
plugin=("${(@)plugin:#*/MonitorMain.swift}")
xcrun swiftc -typecheck "${plugin[@]}" "$slicer_core"/{WAV,Slices,OTFile,Resampler,OctatrackExport,Onsets}.swift \
  "$rytm_plugin/Swift/AvocadoRytmBridge.swift" -import-objc-header "$src/RytmBridge.h" \
  -target arm64-apple-macosx13.0 -module-cache-path /private/tmp/deluge-swift-cache >"$work/plugin.log" 2>&1
grep -E '^/.*: error: ' "$work/plugin.log" | sort -u >"$work/plugin.errors"
test_symbols=$(grep -hoE '^\s*(public |private |fileprivate )?(final )?(struct|class|enum|func|let|var|extension) +[A-Za-z_][A-Za-z0-9_]*' "$src"/Tests/*.swift \
  | awk '{print $NF}' | sort -u | paste -sd'|' -)
new_errors=$(grep -E "'($test_symbols)'" "$work/plugin.errors")
echo "plugin: $(wc -l <"$work/plugin.errors" | tr -d ' ') errors, $(printf '%s' "$new_errors" | grep -c .) naming Tests/ symbols"
[[ -n $new_errors ]] && { failed=1; echo "$new_errors" }
grep -vE "'($test_symbols)'" "$work/plugin.errors" | sed 's/^/  known pre-existing plug-in error (see issue #21): /'
exit $failed
