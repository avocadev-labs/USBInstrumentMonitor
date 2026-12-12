#!/bin/zsh
# Builds the monitor apps into build/ for AVOCADO SYNC releases (avocado.json `build.command`).
# Same bundles as package_apps.sh, but nothing is installed, launched, registered or seeded:
# the release tool stages these paths, and AVOCADO SYNC installs them on each Mac.
set -euo pipefail
src=${0:A:h}
out="$src/build"
binary=/private/tmp/DelugeUSBMonitor-mixer
"$src/build.sh"
mkdir -p "$out/icons"
cp "$src/Tools/make_app_icons.swift" "$out/icons/main.swift"
xcrun swiftc -O "$out/icons/main.swift" "$src/MachineBadge.swift" "$src/DelugeLogo.swift" -o "$out/icons/make_app_icons" \
  -module-cache-path /private/tmp/deluge-swift-cache
"$out/icons/make_app_icons" "$out/icons"
security unlock-keychain -p usbmon-sign ~/Library/Keychains/usbmon-sign.keychain-db 2>/dev/null || true

# name, executable, bundle id, machines, microphone text (as in package_apps.sh)
bundle() {
  local name=$1 exe=$2 id=$3 machines=$4 mic=$5
  local app="$out/$name.app" plist
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Fonts" "$app/Contents/Resources/Buttons"
  cp "$binary" "$app/Contents/MacOS/$exe"
  cp "$src"/Fonts/* "$app/Contents/Resources/Fonts/"
  cp "$src"/Buttons/* "$app/Contents/Resources/Buttons/"
  iconutil -c icns "$out/icons/$name.iconset" -o "$app/Contents/Resources/AppIcon.icns"
  plist="$app/Contents/Info.plist"
  cp "$src/Info.plist" "$plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $name" -c "Set :CFBundleName $name" \
    -c "Set :CFBundleExecutable $exe" -c "Set :CFBundleIdentifier $id" \
    -c "Set :NSMicrophoneUsageDescription $mic" "$plist"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" -c "Add :MonitorMachines array" "$plist"
  for machine in ${(s:,:)machines}; do /usr/libexec/PlistBuddy -c "Add :MonitorMachines: string $machine" "$plist"; done
  # Dev identity keeps the microphone grant across updates; ad hoc re-prompts (CLAUDE.md).
  codesign --force --deep --sign "USB Instrument Monitor Dev" "$app" 2>/dev/null \
    || { echo "$name: Dev identity unavailable, signing ad hoc"; codesign --force --deep --sign - "$app"; }
  echo "built $app"
}
bundle Rytm Rytm local.monitor.rytm rytm "Play selected Analog Rytm USB audio through your Mac output. The Analog Rytm Recorder saves armed tracks as WAV files on this Mac only. Nothing is uploaded."
bundle Octatrack Octatrack local.monitor.octa octa "Play selected Octatrack USB audio through your Mac output. No audio is recorded or uploaded."
bundle DLG DLG local.monitor.dlg deluge "Play selected Deluge USB audio through your Mac output. No audio is recorded or uploaded."
