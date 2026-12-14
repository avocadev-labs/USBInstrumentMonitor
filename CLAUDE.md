# CLAUDE.md — USB Instrument Monitor

Coding guidelines: @~/private-projects/claude-infra/global/guidelines/swift.md, @~/private-projects/claude-infra/global/guidelines/hardware.md

Menu-bar monitor for Elektron/Synthstrom USB instruments: monitors each machine's USB audio on the Mac,
sends MIDI transport and a continuous 24 PPQN clock, and hosts hardware-look panels (Rytm pads/mixer/sound/
sampler/recorder/keyboard control, Octatrack audio/MIDI/sampler/remote/card, Deluge song/synth/kit).
One binary is packaged as three apps: Octatrack.app, Rytm.app (both Overbridge-knob icon) and DLG.app (Deluge).
Stack: Swift/AppKit compiled with `swiftc` (no Xcode, no SwiftPM) plus libanalogrytm C sources in `SDK/`.

Team rules come from the global `CLAUDE.md`; this file only adds project specifics. The detailed per-feature
reference is `README.md` (long: grep it, do not read it whole).

## Commands

| Task | Command |
|---|---|
| Gate (build + self-test + split check) | `AVOCADO_LIVE_LOADER=<path> scripts/check.sh` (exit 0 = pass; prints PASS count; the variable defaults to ~/github/AvocadoLiveLoader) |
| Build | `./build.sh 2>&1 \| grep -v deprecat \| tail -n 40` (binary: /private/tmp/DelugeUSBMonitor-mixer) |
| Self-test | `/private/tmp/DelugeUSBMonitor-mixer --self-test 2>&1 \| tail -n 40` (67 PASS; sends no MIDI) |
| Sampler export test | `Tests/run_sampler_export_test.sh 2>&1 \| tail -n 40` (needs Octatrack Slicer repo + otcheck; temp folder only) |
| Install + relaunch | `./package_apps.sh` (writes /Applications; bump `CFBundleVersion` in Info.plist first) |
| Offscreen renders | `--render-rytm <folder>`, `--render-deluge <folder>` on the built binary |

## Architecture (one line)

`MonitorMain.swift` (copied to main.swift by build.sh; machine self-tests and CLI tools register via `MonitorMachineRegistration` in Octa/Rytm/DelugeMachine.swift) starts `Monitor.swift`'s status items; each machine's panel is an
`extension LaneControls` (Octa*/Rytm*/Deluge* files); `Info.plist` `MonitorMachines` selects machines per app.

## Where things live

```
Monitor*.swift, MIDIClock.swift   app delegate, host abstraction, clock, open on connect (launch agent per app)
Octa*.swift                       Octatrack panel, remote, card arranger, sampler
Rytm*.swift                       Rytm panel, mixer, sound/sampler, recorder, keyboard, perf mode
Deluge*.swift                     Deluge panel, song/synth/kit
SDK/  Buttons/  Fonts/            libanalogrytm C, MKII button sprites, Elektron Pixel Font (ship with the app)
Tests/  Tools/                    self-tests, make_app_icons.swift
build.sh  package_apps.sh         build and install
RYTM_*.md                         feature docs (keyboard, macros, sampler, sections, pad LEDs)
```

## Conventions specific to this project

- New `.swift` file: add it to the explicit `swiftc` list in `build.sh` (no globbing).
- Panel code must stay host-neutral (`monitorDefaults`, `MonitorHost.resourceBundle`, `MonitorHost.isPlugin`, never
  `UserDefaults.standard`/`Bundle.main`): ~/github/AvocadoRytm compiles every `*.swift` here except MonitorMain.swift.
- Features ship with a `--self-test` PASS line; keep the count green.

## Branches

Default `main` = baseline of Rytm.app v63 and lags behind. Installed lineage (Rytm/Octatrack v67, DLG v62):
`dlg-logo-only` (contains knob-icons, octa-remote-tab, rytm-menubar-badge). In flight, each one commit off it, not installed:
`rytm-sections` (SOUND > SECTIONS, 50ca716; pairs with AvocadoRytm `rytm-sections-state`), `octa-card-shortcuts`
(Card keyboard shortcuts/undo, 8c76167), `live-devices` (right-click Max for Live submenu). `button-system`: older hardware-key refactor.

## Workflow

- Plan/decisions: `docs/PLAN.md` and `docs/DECISIONS.md` once created by /plan-project.
- Concurrent Codex/Claude sessions may edit this folder: work in a worktree, re-read before patching.

## Gotchas

- Sign ONLY with identity "USB Instrument Monitor Dev" (keychain ~/Library/Keychains/usbmon-sign.keychain-db, pw usbmon-sign):
  ad-hoc signatures re-prompt for microphone. Never run codesign unattended if the keychain rejects (it hangs).
- build.sh also compiles the Octatrack Slicer exporter from ~/Music/Music Production/Hardware/Octatrack Slicer/Sources/Core.
- Never move Overbridge out of /Applications/Elektron. Source lives under iCloud-synced Documents; stale `*.app`/zip copies are gitignored.
- Rytm-only distributable "Rytm MKII Monitor" is built from ~/Documents/USB Instrument Monitor Release/build_release.sh
  (patches a source copy; add new .swift files to its `swift_files`).
- Hand-tests on hardware are often pending; check memory notes before claiming a feature works.
