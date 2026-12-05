#!/bin/zsh
# Packages the monitor binary from build.sh as two menu-bar apps in /Applications:
#   Octatrack.app and Rytm.app (Overbridge-style OT / AR knob) and DLG.app (Deluge, pixel logo).
# All run the same binary; Info.plist `MonitorMachines` picks the machines. Run ./build.sh first.
set -euo pipefail
src=${0:A:h}
work=/private/tmp/monitor-apps
binary=/private/tmp/DelugeUSBMonitor-mixer
mkdir -p "$work"
cp "$src/Tools/make_app_icons.swift" "$work/main.swift"
xcrun swiftc -O "$work/main.swift" "$src/MachineBadge.swift" "$src/DelugeLogo.swift" -o "$work/make_app_icons" \
  -module-cache-path /private/tmp/deluge-swift-cache
"$work/make_app_icons" "$work"
security unlock-keychain -p usbmon-sign ~/Library/Keychains/usbmon-sign.keychain-db 2>/dev/null || true

# name, executable, bundle id, machines, microphone text, bundle whose settings a first install starts from
package() {
  local name=$1 exe=$2 id=$3 machines=$4 mic=$5 seed=$6
  local app=/Applications/"$name.app" plist
  pkill -x "$exe" 2>/dev/null || true
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Fonts" "$app/Contents/Resources/Buttons"
  cp "$binary" "$app/Contents/MacOS/$exe"
  cp "$src"/Fonts/* "$app/Contents/Resources/Fonts/"
  cp "$src"/Buttons/* "$app/Contents/Resources/Buttons/"
  iconutil -c icns "$work/$name.iconset" -o "$app/Contents/Resources/AppIcon.icns"
  plist="$app/Contents/Info.plist"
  cp "$src/Info.plist" "$plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $name" -c "Set :CFBundleName $name" \
    -c "Set :CFBundleExecutable $exe" -c "Set :CFBundleIdentifier $id" \
    -c "Set :NSMicrophoneUsageDescription $mic" "$plist"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" -c "Add :MonitorMachines array" "$plist"
  for machine in ${(s:,:)machines}; do /usr/libexec/PlistBuddy -c "Add :MonitorMachines: string $machine" "$plist"; done
  # First install only: start from the settings of the app it replaces.
  defaults read "$id" >/dev/null 2>&1 || defaults export "$seed" - | defaults import "$id" -
  codesign --force --deep --sign "USB Instrument Monitor Dev" "$app" 2>/dev/null \
    || { echo "$name: Dev identity unavailable, signing ad hoc (microphone permission will re-prompt)"; codesign --force --deep --sign - "$app"; }
  touch "$app"; /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
  open "$app"
}
package Octatrack Octatrack local.monitor.octa octa "Play selected Octatrack USB audio through your Mac output. No audio is recorded or uploaded." local.monitor.elektron
package Rytm Rytm local.monitor.rytm rytm "Play selected Analog Rytm USB audio through your Mac output. The Analog Rytm Recorder saves armed tracks as WAV files on this Mac only. Nothing is uploaded." local.monitor.elektron
package DLG DLG local.monitor.dlg deluge "Play selected Deluge USB audio through your Mac output. No audio is recorded or uploaded." local.deluge.usbmonitor
