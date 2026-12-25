# Plan: Octatrack Card explorer (2026-12-25)

Goal: grow the existing Octatrack Card window (OctaCardWindow*) into a semantic explorer of the card:
Sets, Projects, Banks, Patterns, Parts, Kits, Tracks, Scenes and Samples, with two-way references,
while keeping today's folder/sample view, keys, mount watcher, Mac mirror, undo and file operations.
No new window, tab or parser. Approved mock-up: https://claude.ai/artifact/11w653yXTxZ649RkGohXsc

Decisions (2026-12-25):
- One window: OctaCardWindowController stays the only card window; the folder list becomes a structure tree
  with a "Files (raw folders)" node that keeps the current view.
- One parser: ot-project-merger (avocadev-labs/ot-project-merger, Rust, AGPL) gets an `explore` command that
  prints the object graph as JSON; the app runs it. No Swift Bank/Part parser.
- Firmware on the unit: OT-140C-otmin-scenes-usb-in4-KITS-SIDETRACK-SV4 (confirmed by the user). Kits live in
  `otmka.kits`/`otmkb.kits` (16 per project); SIDETRACK marks sit in Part bytes at file offset 69 + 30 x track.
- Read-only first. Every later edit: verified backup, dry run, explicit approval, merger validator, rollback.
  Never write while the Octatrack uses the card (CARD MODE only, card mounted in USB DISK MODE).

Run mode: auto

## Tasks
- [x] 1. Fix the empty CARD: find the set on the card instead of the hard-coded `SET_DORCULA_MAIN`
      (OctaCardStore.swift:6, OctaSamplerAudio.swift:89, OctaCardCommands.swift:133-144); point the Mac mirror
      at the real backup folder (~/Music/Music Production/Hardware/Octatrack/Projects/...) and the send script
      at Octatrack/Software/octa_send.py. Bug fix, no visible design change.
- [ ] 2. ot-project-merger: `explore <set>` prints sets, projects, banks, patterns (trigs, BPM, Part/Kit),
      parts, kits, tracks, sample slots and every reference as JSON, with a field-status tag per field
      (supported / partial / unknown, raw bytes kept). Separate repo; its own gate and review.
- [ ] 3. Card window: structure tree + pattern grid (16 x 16, coloured by shared Part/Kit) from the `explore`
      JSON; breadcrumbs; the Files node keeps today's view. Read-only.
- [ ] 4. Inspector: fields with status tags, owned vs shared, "used by" references both ways, search.
- [ ] 5. Make Unique and other edits as dry-run previews only (no writes), within the 16-Kit capacity.
- [ ] 6. Validated edits: backup, approval, write, merger verify, rollback. Needs its own design check first.

Later: the Octa* files move to avocadev-labs/OctatrackMonitor (task 4 of the split plan below).

---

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
