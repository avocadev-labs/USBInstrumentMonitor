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
- [ ] 1. Untangle: remove cross-machine references (Rytm*/Octa*/Deluge* files that name each other) behind
      the existing `MonitorMachines` switch, so each machine's files compile with only the shared core. One binary still.
- [ ] 2. Create `avocadev-labs/AvocadoMonitorCore` (shared files, history kept with git filter-repo), with check.sh.
- [ ] 3. Create `avocadev-labs/RytmMonitor` (Rytm* + Sidecar* + SDK/, core submodule), avocado.json for Rytm.app, check.sh/land.sh.
- [ ] 4. Create `avocadev-labs/OctatrackMonitor` (Octa*), avocado.json for Octatrack.app.
- [ ] 5. Create `avocadev-labs/DLGMonitor` (Deluge*), avocado.json for DLG.app + DLG Standalone.app.
- [ ] 6. Retire USBInstrumentMonitor: first releases of the three new repos, check Avocado Sync adopts the
      installed apps (same bundle ids) without a double install, then archive the old repo.
- [ ] 7. Ship + verify on the second Mac: three entries, each updates on its own.
