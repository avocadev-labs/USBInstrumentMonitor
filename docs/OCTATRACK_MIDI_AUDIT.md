# Octatrack MKII companion — bidirectional MIDI audit (2026-11-05)

Branch `octa-midi-audit` off `dlg-logo-only` c60a1b9 (installed lineage, Octatrack.app v67). Unit: Octatrack MKII on
**OCTABAM1** (stock OS 1.40C + octabam USB module only). Sources: Elektron *Octatrack MKII User Manual OS 1.40C* (2026-08-27 PDF,
§8.7 pp. 39–41, §18.3–18.4 p. 112, Appendix C pp. 137–141); github.com/sambanks/octabam `main` @ 7668065 (2026-11-04);
earlier research in `~/Documents/Research/reports/` (`octatrack_midi_map.csv`, *Octabam capabilities 2026-11-02*).

Legend — **DOC** verified in the manual · **REPO** stated in octabam's repo/disassembly · **SRC** implemented ·
**AUTO** covered by `--self-test` / `--octa-loopback-test` · **HW** tested on the real unit · **N/A** unsupported by the protocol ·
**OPEN** needs investigation.

## 1. Architecture (as found)

One Swift/AppKit binary packaged as Octatrack.app / Rytm.app / DLG.app. The Octatrack panel (`OctaPanel.swift`, `extension LaneControls`)
has four tabs: AUDIO (OctaBAM 20-ch USB audio monitor), MIDI (transport + M1–M8 keys), SAMPLER, REMOTE. MIDI lives in two CoreMIDI clients:

| Client | File | Role |
|---|---|---|
| `MachineTransport("octa")` | `Monitor.swift` | Start/Continue/Stop out, 24 PPQN clock out (`MIDIClock.swift`), incoming clock → BPM + transport state |
| `OctaRemoteLink` | `OctaRemoteLink.swift` | REMOTE tab: CC / note / PC out, CC / PC in → `OctaRemoteState` |

CoreMIDI sources are not exclusive, so both clients and Ableton Live can listen to the same port without conflict. AVO ROUTE opens **no**
MIDI by design; it opens this panel with the distributed notification `local.monitor.togglePanel` (object `"octa"`,
`Monitor.panelRequested`). MIDI to the Octatrack is therefore already centralised in this app; nothing was added to AVO ROUTE.

## 2. Communication capability matrix

| Feature | Direction | Message | DOC | SRC | AUTO | HW | Notes |
|---|---|---|---|---|---|---|---|
| Device detection | — | port "Elektron Octatrack DPS-1" | REPO | ✓ | ✓ (manual-pick path) | **✓ 11-05** | AUTO matches "octatrack"; DIN = PORT pick |
| Incoming MIDI clock | OT→Mac | F8 | DOC | ✓ | ✓ | **✓ 11-05** ≈116 BPM | CLK lamp; BPM in MIDI tab |
| Transport out | Mac→OT | FA / FB / FC | DOC | ✓ | — | — | needs TRANSPORT RECEIVE |
| Transport in | OT→Mac | FA / FB / FC | DOC | ✓ | ✓ | — | needs TRANSPORT SEND |
| Clock out | Mac→OT | F8 | DOC | ✓ (default ON 120) | — | — | only matters with CLOCK RECEIVE on |
| Knob pages SRC/AMP/LFO/FX1/FX2 | both | CC 16–45, track channel | DOC | ✓ | ✓ | — | in: only on panel turns, needs AUDIO CC OUT EXT |
| Track level | both | CC 46 | DOC | ✓ | ✓ | — | |
| Cue level | both | CC 47 | DOC | — | — | — | not on the surface |
| Crossfader | both | CC 48 | DOC | ✓ | ✓ | — | see §5 |
| Mute | both | CC 49 | DOC | ✓ | ✓ | — | |
| Solo / cue | both | CC 50 / 51 | DOC | — | — | — | not on the surface |
| Scene A / B | both | CC 55 / 56, value 0–15 | DOC (range REPO) | ✓ | ✓ | — | offset setting kept (default 0) |
| Send request | Mac→OT | CC 61 = 0 (receive-only) | DOC | ✓ SYNC key | ✓ | probe 10-29: CC OUT was INT | |
| Pattern select | Mac→OT | CC 0 (bank half) + PC | not in manual (community + firmware) | ✓ | ✓ | — | needs PROG CH RECEIVE |
| Pattern report | OT→Mac | PC on PROG CH SEND | DOC | ✓ **fixed** | ✓ | — | was read on the receive channel |
| Trig notes | Mac→OT | notes 24–31 / 36–43 | DOC | ✓ | ✓ | — | |
| Trig notes from unit | OT→Mac | notes | DOC | monitor only | ✓ | — | |
| MIDI-track mutes/solos | both | CC 112–127 | DOC | — | — | — | M1–M8 keys are a visual selection only |
| SysEx state / dump | — | — | DOC: OS upgrade only, DIN only | N/A | | | no parameter SysEx exists |
| P-lock / scene-morph / part change feedback | OT→Mac | — | DOC: knob turns + trig keys only | N/A | | | no firmware reports morphed values |
| Manual IN/OUT, DIN mode, Offline | — | — | — | ✓ **new** | ✓ | — | PORT key |
| Activity lamps, monitor | — | — | — | ✓ **new** | ✓ | — | MON key, IN/OUT/CLK |
| Feedback-loop / echo protection | — | — | — | ✓ | ✓ | — | see §4 |

## 3. OctaBAM compatibility

| Question | Answer | Basis |
|---|---|---|
| USB MIDI on macOS | class-compliant, one port "Elektron Octatrack DPS-1" in + out | REPO; **HW ✓** (seen 11-05) |
| Bidirectional | yes; mirrors DIN (same bytes and channels); unit→host died after replug before the 9 Oct fix | REPO; clock in **HW ✓** |
| USB audio | 44.1 kHz/24-bit UAC2, 20 out: T1–T8 on 1–16 (post-FX, pre-fader), MAIN 17–18, CUE 19–20; no input in OCTABAM1 | REPO; HW ✓ (10-24) |
| Extra MIDI controls | not in OCTABAM1. Optional modules: CC FEEDBACK (every Part knob change, echo once, ≤120 msg/s, never p-locks or scene morphs), CC MAP (page-2 knobs → CC 102–111/14/15, not yet flashed upstream), MIDI SCENES | REPO, "cursory testing on Sam's MKII" |
| Crossfader over USB | same stock CC 48 on the mirrored port; no dedicated feature | REPO (inference) |
| State query | none; SysEx/EP0 query only proposed (issue #978) | REPO |
| Dual clock USB + DIN | broken in OCTABAM1; upstream "DIN first" fix (#944, 1 Nov) is emulation-tested only | REPO |
| Experimental | v0.4 `octabam` remix "has not run on a unit"; USB TRACKS OFF/POST, MASTER, IN untested | REPO |

## 4. Broken or incomplete (found) → fixes

1. **Pattern reports ignored.** Incoming PC/CC 0 were only accepted on the PROG CH *receive* channel; the unit sends on PROG CH *SEND*
   (this project: ch 9, receive/auto: 10). → `OctaRemoteChannels.programSend` (+ AUTO rule from manual 8.7.2), PORT menu setting.
2. **Scene offset one-way.** Outgoing CC 55/56 added the offset, incoming did not subtract it. → both directions.
3. **Sent values shown as device state.** Every send overwrote the model as if confirmed. → `OctaRemoteState.confirmed`; knobs show a
   dashed arc until the unit itself reports the value (the knob already had an unused `pending` style).
4. **No echo guard.** A CC FEEDBACK firmware echoes once; a late value would yank a knob being dragged. → unit messages for a value sent
   < 250 ms ago are ignored. Received values are never re-sent (programmatic knob updates do not fire `onChange`; loopback-tested).
5. **USB-only, no manual ports.** Both clients matched names only. → `OctaMIDIPorts.swift`: AUTO / picked IN / picked OUT by unique ID /
   Offline; remote *and* transport/clock follow it (no split ports, no USB+DIN doubling: one source only, a missing picked port never
   falls back to USB).
6. **No monitor / activity.** → MON key (last 64 in/out messages on the LCD), IN / OUT / CLK lamps, footer names the port (USB/DIN) and
   which side is missing.
7. **Left as is (reported):** MIDI tab M1–M8 keys only colour the track keys and send nothing; cue level, solo, cue, MIDI-track CC 112–127
   are not on the surface; the Rytm-only release script (`~/Documents/USB Instrument Monitor Release/build_release.sh`) uses an older
   file layout and is unaffected.

## 5. Crossfader

1. **Hardware → app:** the unit transmits CC 48 when the fader moves *only* with AUDIO CC OUT = EXT or INT+EXT (this project was INT on
   10-24/10-29). Channel is not in the manual; the app accepts CC 48 on any channel. → hardware test H3.
2. **App → hardware:** CC 48 received sets the morph position (scene interpolation); the physical fader does not move, and the next touch
   jumps back to its physical position. octabam's disassembly stores incoming CC 48 as `127 − value` internally; which end is scene A must
   be confirmed on the unit (H4). No firmware reports the *morphed* parameter values; only the fader position.
3. **To Ableton Live:** Live opens the same "Elektron Octatrack DPS-1" source itself (Preferences > Link/Tempo/MIDI: Track = On for the
   input), then MIDI-map CC 48 or route it into a Max for Live device (OT Crossfader.amxd). The app does not relay MIDI, so nothing is
   duplicated. If Live also *sends* clock/transport to the unit, turn the app's clock off (MIDI tab) to avoid two clock sources.
4. **DIN vs USB:** OctaBAM mirrors DIN, so the bytes are identical; pick the DIN interface under PORT to use it (H8).

## 6. Automated results (2026-11-05, private build of this branch)

- `--self-test`: **46 PASS** (baseline 45 + `Octatrack sync`), exit 0. Updated: `Octatrack Remote … pattern = CC0 + PC on PROG CH SEND`.
- `--octa-loopback-test`: **6/6 PASS** — manual IN/OUT by unique ID (labelled DIN); Mac→unit bytes unchanged and once; unit→Mac CC/PC/Start
  decoded + clock reported; received values become confirmed state; nothing received is sent back; Offline sends nothing and keeps listening.
- Offscreen render of the REMOTE tab: PORT / MON in the fifth row of the right column, lamps fit beside the footer.
- Passive hardware probe (sent nothing): ports `Elektron Octatrack DPS-1` in/out present; 372 clock ticks in 8 s ≈ 116 BPM; no CC/PC.

## 7. Hardware tests still to run (in this order)

Unit setup first — PROJECT > MIDI: CHANNELS T1–T8 = 1–8, AUTO 10; CONTROL: AUDIO CC IN on, **AUDIO CC OUT = INT+EXT**;
SYNC: PROG CH SEND on (note its channel), PROG CH RECEIVE on, TRANSPORT RECEIVE on. Open Octatrack > REMOTE, press MON.

| # | Do | Expect |
|---|---|---|
| H1 | Footer / PORT | footer names `USB · Elektron Octatrack DPS-1`; CLK lamp blinks while the unit sends clock |
| H2 | Turn T1 SRC knob A on the unit | MON `IN ch1 CC16 = …`; screen value updates; knob arc solid (confirmed) |
| H3 | Move the physical crossfader | `IN chN CC48 = …`, on-screen fader follows; note N |
| H4 | Drag the app's fader to 0 then 127 | unit morphs; note which end is scene A |
| H5 | Option-click T1 in the app | T1 mutes on the unit; MON shows `OUT ch1 CC49 = 127` (stock firmware never confirms a received mute) |
| H6 | Change pattern on the unit | `IN chX PC …`; set PORT > PROG CH SEND = X if the header does not follow |
| H7 | PTN mode, press a trig in the app | unit queues that pattern (needs PROG CH RECEIVE) |
| H8 | SCN A + trig 1 on the unit | `IN … CC55 = 0` → scene 1 (keeps offset 0) |
| H9 | PORT > Offline, move app knobs | footer OFFLINE, MON shows nothing out, unit unchanged |
| H10 | Unplug + replug USB | footer → NOT CONNECTED → port again without restart (octabam replug bug: if IN stays dead, power-cycle) |
| H11 | DIN: cable unit MIDI OUT/IN to the DOREMiDi interface, PORT > IN/OUT = DOREMiDi | H2/H3 work identically |
| H12 | Live open on the same port | app and Live both see H3; only one clock source sending |
