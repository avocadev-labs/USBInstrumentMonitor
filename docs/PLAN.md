# Plan: split into three apps in Avocado Sync (2026-12-13)

Goal: Rytm, Octatrack and DLG each become their own repo, own `avocado.json`, own release and version,
and appear as three separate entries in Avocado Sync (instead of the single "Rytm · Octatrack · DLG").

Decision (2026-12-13): split into 3 repos rather than one repo with several listings.
Approach: shared code (Monitor*, MIDIClock, HardwareKeys*, MachineBadge, ElektronLogo, Fonts, Buttons)
moves to a fourth repo, `AvocadoMonitorCore`, vendored into each app repo as a git submodule (the apps
build with `swiftc`, no SwiftPM). Bundle ids stay (`local.monitor.rytm/.octa/.dlg`) so installed apps,
settings and the microphone grant carry over.

Run mode: auto

## Tasks
- [x] 1. Untangle: remove cross-machine references (Rytm*/Octa*/Deluge* files that name each other) behind
      the existing `MonitorMachines` switch, so each machine's files compile with only the shared core. One binary still.
      Measured 2026-12-13 with `scripts/check_split.sh` (typecheck of core + one machine): far over one ~300-line task,
      so split into 1a–1e. Baseline: rytm subset fails only on Octa style helpers; octa/deluge fail on
      MonitorMain.swift (self-tests/renders of all machines) and Monitor.swift `LaneControls` (stores Rytm/Deluge/Octa state).
  - [x] 1a. Move the de-facto shared panel look (`octaFont`, `octaPixelText`, `OctaMetrics`, `panelRect`,
        `OctaPanelView`, `OctaCheckCell`, `rytmWhite`, `DelugeLamp`, `OctaRemoteKnob`) into a shared `PanelStyle.swift`.
  - [x] 1b. MonitorMain.swift: per-machine self-tests and `--render-*` flags register through a `MonitorMachine`
        table in core; each machine file adds its own entry.
  - [x] 1c. Monitor.swift `LaneControls`: move per-machine stored state into one state object per machine behind a
        small protocol (build, layout, transport, selection hooks) so core names no machine type.
        Done: `LaneMachine` (MonitorMachineRegistry.swift) + Octa/Rytm/DelugeLaneState.swift, made via the registry.
        Left for 1d (check_split, unique sites rytm 8 / octa 10 / deluge 12): all in Monitor.swift outside LaneControls.
  - [x] 1d. `Monitor.swift` helpers that are machine logic (`octaTrackLight`, `toggleOctaMono`, `SidecarDot`,
        `allMachines`/`liveHardware` lists, `SidecarWatch` start, `OctaBAMDetector.observe`) move to their machine.
        Done: `MonitorMachineEntry` (names, Live hardware, logo, footer style, menu items, launch hooks) + `LaneMachine`
        (`markTick`, `markBadge`, `transportRefresh`); also `HardwareKeyArt`, `StatusLamp`, `OctaRemoteKnob` in core.
  - [x] 1e. `scripts/check_split.sh` exits 0 for all three subsets; add it to the gate.
        Done: `scripts/check.sh` = build.sh + `--self-test` + check_split.sh.
- [x] 2. Create `avocadev-labs/AvocadoMonitorCore` (shared files, history kept with git filter-repo), with check.sh.
      Done locally at ~/github/AvocadoMonitorCore (not on GitHub yet; no remote). Gate = typecheck of core alone.
- [ ] 3. Create `avocadev-labs/RytmMonitor` (Rytm* + Sidecar* + SDK/, core submodule), avocado.json for Rytm.app, check.sh/land.sh.
- [ ] 4. Create `avocadev-labs/OctatrackMonitor` (Octa*), avocado.json for Octatrack.app.
- [ ] 5. Create `avocadev-labs/DLGMonitor` (Deluge*), avocado.json for DLG.app + DLG Standalone.app.
- [ ] 6. Retire USBInstrumentMonitor: first releases of the three new repos, check Avocado Sync adopts the
      installed apps (same bundle ids) without a double install, then archive the old repo.
- [ ] 7. Ship + verify on the second Mac: three entries, each updates on its own.
