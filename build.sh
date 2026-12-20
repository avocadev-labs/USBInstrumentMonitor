#!/bin/zsh
set -euo pipefail
app_source_dir=${0:A:h}
app_build_dir=/private/tmp/rytm-mixer-build
# The SAMPLER tab exports through the Octatrack Slicer's tested WAV/.ot exporter; compiled from its repo, never copied.
slicer_core=~/Music/"Music Production/Hardware/Octatrack Slicer/Sources/Core"
# The right-click "Max for Live" submenu and its Live client, compiled from the Avocado Live Loader repo.
live_loader=${AVOCADO_LIVE_LOADER:-$HOME/github/AvocadoLiveLoader}
mkdir -p "$app_build_dir"
cp "$app_source_dir/MonitorMain.swift" "$app_build_dir/main.swift"
for unit in sysex global kit settings; do
  clang -O2 -target arm64-apple-macosx13.0 -c "$app_source_dir/SDK/$unit.c" -o "$app_build_dir/$unit.o"
done
xcrun swiftc -O "$app_build_dir/main.swift" "$app_source_dir/Monitor.swift" "$app_source_dir/MonitorHost.swift" "$app_source_dir/MonitorMachineRegistry.swift" "$app_source_dir/MonitorSelfTest.swift" "$app_source_dir/MonitorOpenOnConnect.swift" "$app_source_dir/OctaMachine.swift" "$app_source_dir/OctaLaneState.swift" "$app_source_dir/DelugeMachine.swift" "$app_source_dir/DelugeLaneState.swift" "$app_source_dir/RytmMachine.swift" "$app_source_dir/RytmLaneState.swift" "$app_source_dir/RytmMixer.swift" "$app_source_dir/MIDIClock.swift" "$app_source_dir/MidihubStatus.swift" \
  "$app_source_dir/PanelStyle.swift" "$app_source_dir/PanelControls.swift" "$app_source_dir/OctaStyle.swift" "$app_source_dir/HardwareKeyStyle.swift" "$app_source_dir/HardwareKeys.swift" "$app_source_dir/ElektronLogo.swift" "$app_source_dir/MachineBadge.swift" "$app_source_dir/DelugeLogo.swift" "$app_source_dir/OctaPanel.swift" "$app_source_dir/OctaSidetrackKey.swift" "$app_source_dir/OctaBAMDetector.swift" "$app_source_dir/RytmPanel.swift" "$app_source_dir/RytmFinish.swift" "$app_source_dir/RytmButtonArt.swift" "$app_source_dir/RytmPerformance.swift" "$app_source_dir/RytmPerformanceSwitch.swift" "$app_source_dir/RytmPower.swift" "$app_source_dir/RytmDisplay.swift" "$app_source_dir/RytmTransport.swift" "$app_source_dir/RytmRecorder.swift" "$app_source_dir/RytmRecorderWindow.swift" \
  "$app_source_dir/DelugeSong.swift" "$app_source_dir/DelugeDevice.swift" "$app_source_dir/DelugeFollowParams.swift" "$app_source_dir/DelugeCardFiles.swift" "$app_source_dir/DelugeFollowSetup.swift" "$app_source_dir/DelugePreset.swift" "$app_source_dir/DelugePresetWindow.swift" "$app_source_dir/DelugeCommands.swift" "$app_source_dir/DelugeParamsWindow.swift" "$app_source_dir/DelugeStyle.swift" "$app_source_dir/DelugePanel.swift" "$app_source_dir/DelugeInstrument.swift" "$app_source_dir/DelugeScreenMirror.swift" "$app_source_dir/DelugeFollowConfig.swift" "$app_source_dir/DelugeSynthPage.swift" \
  "$app_source_dir/OctaRemoteModel.swift" "$app_source_dir/OctaMIDIPorts.swift" "$app_source_dir/Tests/OctaMIDILoopbackTest.swift" "$app_source_dir/OctaRemoteLink.swift" "$app_source_dir/OctaRemoteViews.swift" "$app_source_dir/OctaRemoteSurface.swift" \
  "$app_source_dir/OctaCardModel.swift" "$app_source_dir/OctaCardStore.swift" "$app_source_dir/OctaCardTable.swift" "$app_source_dir/OctaCardWindow.swift" "$app_source_dir/OctaCardShortcuts.swift" "$app_source_dir/OctaCardCommands.swift" "$app_source_dir/Tests/OctaCardKeysSelfTest.swift" \
  "$app_source_dir/RytmMixerStrip.swift" "$app_source_dir/RytmMixerPanel.swift" "$app_source_dir/RytmSnapshots.swift" "$app_source_dir/RytmDriveProtocol.swift" "$app_source_dir/RytmDriveLink.swift" "$app_source_dir/RytmSamplerParams.swift" "$app_source_dir/RytmFXParams.swift" "$app_source_dir/RytmTrigParams.swift" "$app_source_dir/RytmSamplerLink.swift" "$app_source_dir/RytmSamplerViews.swift" "$app_source_dir/RytmSamplerWorkspace.swift" "$app_source_dir/RytmSections.swift" "$app_source_dir/RytmSectionViews.swift" \
  "$app_source_dir/RytmMacros.swift" "$app_source_dir/RytmMacroLink.swift" "$app_source_dir/RytmMacroViews.swift" \
  "$app_source_dir/SidecarModel.swift" "$app_source_dir/SidecarLink.swift" "$app_source_dir/SidecarPanel.swift" "$app_source_dir/SidecarAlerts.swift" "$app_source_dir/SidecarSend.swift" "$app_source_dir/SidecarWebPage.swift" "$app_source_dir/SidecarStorage.swift" "$app_source_dir/SidecarStorageWindow.swift" "$app_source_dir/SidecarFiles.swift" "$app_source_dir/SidecarFileOps.swift" "$app_source_dir/SidecarFilesWindow.swift" "$app_source_dir/SidecarStatusTiles.swift" "$app_source_dir/SidecarStatusWindow.swift" \
  "$app_source_dir/RytmKeyboardKeys.swift" "$app_source_dir/RytmKeyboardActions.swift" "$app_source_dir/RytmKeyboardBindings.swift" "$app_source_dir/RytmKeyboardEngine.swift" \
  "$app_source_dir/RytmLocalSequencer.swift" "$app_source_dir/RytmKeyboardDispatcher.swift" "$app_source_dir/RytmKeyboardViews.swift" "$app_source_dir/RytmKeyboardHost.swift" \
  "$app_source_dir/RytmKeyboardReference.swift" "$app_source_dir/RytmKeyboardGuide.swift" "$app_source_dir/RytmKeyboardReport.swift" "$app_source_dir/Tests/RytmKeyboardSelfTest.swift" \
  "$app_source_dir/OctaSamplerModel.swift" "$app_source_dir/OctaSamplerAudio.swift" "$app_source_dir/OctaSliceEdit.swift" "$app_source_dir/OctaSamplerViews.swift" "$app_source_dir/OctaSamplerWorkspace.swift" \
  "$slicer_core/WAV.swift" "$slicer_core/Slices.swift" "$slicer_core/OTFile.swift" "$slicer_core/Resampler.swift" "$slicer_core/OctatrackExport.swift" "$slicer_core/Onsets.swift" "$live_loader/Swift/LiveDeviceLoader.swift" \
  "$app_build_dir/sysex.o" "$app_build_dir/global.o" "$app_build_dir/kit.o" "$app_build_dir/settings.o" \
  -import-objc-header "$app_source_dir/RytmBridge.h" -target arm64-apple-macosx13.0 \
  -o /private/tmp/DelugeUSBMonitor-mixer -framework Cocoa -framework AVFoundation \
  -framework AudioToolbox -framework CoreMIDI -framework CoreAudio -framework Accelerate \
  -module-cache-path /private/tmp/deluge-swift-cache
# The MKII button sprites (RytmButtonArt.swift) next to the binary, as the app bundle has them in Resources/Buttons.
rsync -a --delete "$app_source_dir/Buttons/" /private/tmp/Buttons/
