# RYTM › SOUND › SECTIONS

SECTIONS is the first key of the SOUND page row. It shows the selected track (the 12 track keys stay on top) as ten
sections, each open or closed on its own. Every open section has the same body height (`RytmSectionMetrics`). The
open / closed state and the selected section are stored in the monitor defaults (`rytmSectionsExpanded`,
`rytmSectionSelected`), so Rytm.app and the Avocado Rytm plug-in share them.

## Why no new code paths

A section owns no parameter. Its knobs are entries of the existing tables, and they are read and written through the
same `RytmSamplerLink` the full pages use (kit dump read-back, CC / NRPN out, white / orange / red value dots). The
focused view of a section is the existing full page, so there is still one editor per parameter group. The VST3 / AU
build compiles this folder by glob (`cmake/RytmPanelLibrary.cmake`), so it picks up the sections as soon as the
folder is on this branch.

| # | Section | Knobs (source table) | Focused view |
|---|---------|----------------------|--------------|
| 1 | SOUND · KIT | facts only: kit name, track, machine, MIDI channel | LIBRARY (project slots / +Drive) |
| 2 | SYNTH | the machine's 8 SRC slots (`rytmMachines`) | SRC (machine menu) |
| 3 | SAMPLE | `rytmSampleParams` (TUN FIN BR SMP STA END LOP LEV) | SMPL (waveform, markers) |
| 4 | FILTER | `rytmFilterParams` FRQ RES TYP ENV | FLTR |
| 5 | FILTER ENV | `rytmFilterParams` ATK DEC SUS REL; RESTART (ENV RESET) shown read-only | FLTR |
| 6 | AMP | `rytmAmpParams` ATK HLD DEC OVR PAN VOL; ACCENT shown read-only | AMP |
| 7 | MODULATION | `rytmLFOParams` (all 8) | LFO |
| 8 | FX | track DEL / REV sends + FX track DELAY VOL, REVERB VOL, DIST AMT, COMP THR / MIX / VOL (`rytmFXPages`) | FX |
| 9 | PERFORMANCE | facts only | PADS › PERF (macro inspector; SCNE for scenes) |
| 10 | SEQUENCER | TRIG defaults block (`rytmTrigPages(track:)[0]`) + the pattern's lock count | TRIG |

The self-test (`rytmSectionsSelfTest`) checks that every sound parameter of the SMPL / FLTR / AMP / LFO tables sits in
exactly one section, that the FX knobs come from the FX table, and that the controller spec offers no locked parameter.

## Not exposed (no protocol)

Only controls the panel can already send are shown. These have no CC, NRPN or confirmed dump location, so they stay
on the machine or are shown read-only:

- Kit / sound load and save, sound browser: no MIDI command. A kit load exists only as the unofficial work-buffer
  route used by Rytm Switcher; it is not wired here.
- Velocity and aftertouch modulation (amounts, destinations): no CC / NRPN; not decoded from the sound dump yet.
- ACCENT, ENV RESET (filter envelope restart): menu-only sound settings; shown from the dump, not sent.
- Scene recall: CC 92's value format is undocumented, so nothing is sent. Macro / scene locks: read-only inspector.
- Per-step trigs, p-locks, microtiming, retrigs, pattern writes: no MIDI command. The keyboard layer's sequencer is
  the local editor (`RytmLocalSequencer.swift`). Mutes: PADS › MUTE (CC 94).

## Keys and mouse

- Click a header: select. `+` / `−` or Space: open / close. Double-click, OPEN or Return: focused view.
- ↑ / ↓ move the selection while the stack has focus. With keyboard capture on, the capture layer keeps its own
  arrow bindings (SOUND page / encoder), so these keys reach the stack only with capture off.
- The SECTIONS key returns from a focused page.

## Max for Live controllers

`DelugeUSBMonitor --rytm-sections-spec <file>` writes `RYTM_SECTIONS_CONTROLLERS.json`: per section, the controls a
lightweight device may send. Each control has its label, name, CC, NRPN MSB / LSB, 14-bit flag, range,
`channel: track | fx` and, on the FX track, its `block`. SYNTH lists the CC 16–23 map per machine. A device built on it
is a controller only. It sends what the panel sends on the same channels, and the panel picks the change up
from the Rytm's read-back. No device has been built yet. Regenerate the JSON when a table changes.

## Not verified

Rendered offscreen only (`--render-rytm`: `smpl-sections*.png`). Not clicked in the real window, not in Live, and
not checked with the Rytm connected.
