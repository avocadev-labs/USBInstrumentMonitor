# RYTM › PADS › SCNE / PERF inspector

PADS view mode keys (row above the pads): **PLAY | MUTE | CHRO | SCNE | PERF**, stored in UserDefaults `rytmPadMode`
(default MUTE = the old pad behaviour). In SCNE / PERF a click on a pad only selects it for the inspector below the grid;
nothing is sent to the Rytm. Files: `RytmMacros.swift` (decode + parameter names + maths), `RytmMacroLink.swift` (read-only MIDI),
`RytmMacroViews.swift` (mode keys, pad overlays, inspector). Added 2026-10-31.

## EDIT states and pad LEDs (2026-10-31)

Hold the **SCNE** or **PERF** key ≥ 0.5 s = SCENE EDIT / PERF EDIT, as a long press of the Rytm's SCENE / PERFORMANCE key does.
It is a state inside PADS (LED on the key, accent frame on the inspector), not another view; hold again or press any mode key to
leave it. A pad click never changes mode: it selects the pad for the inspector (white ring) and sends nothing.

| state | pads |
|---|---|
| SCNE | active scene (kit `current_scene_id` @0x9D8, libanalogrytm, unconfirmed) blue, others unlit |
| SCENE EDIT | all cyan |
| PERF | unlit; pink while held with the mouse or while the Rytm sends that pad's pressure CC |
| PERF EDIT | all green (mute-mode green) |
| CHRO | per pad by its note's octave: dark blue 12–23, violet 24–35, turquoise (cyan) 36–47, yellow 48–59 |

EDIT adds each lock's pool slot (#1–48), outlines the stored value (scene value / perf depth) and shows used / free pool slots.
It stays read-only: Mac-side lock editing would need a kit dump send, which this app never does (RYTM_SAMPLER.md rule).
Code: `rytmPadLED`, `rytmPadModeAfter`, `RytmHoldKey` in `RytmMacroViews.swift`; self-test `rytmPadEditSelfTest`.

## Where the data comes from

- Kit work buffer (`ar_kit_request_x`, reply 0x58) every 1.5 s while SCNE / PERF is shown; global dump every 5 s for
  PERF CHANNEL (@0x1B). Own CoreMIDI client; only dump *requests* are sent.
- Live pressure: CC 35, 36, 37, 39–47 (= PERF 1–12, manual C.4) on the PERF CHANNEL only. Without those CCs the LIVE column
  shows "–" and the bars show the full-depth range; nothing is animated from guesses.
- Base values: the track's own value in the same kit dump (sound offset table of RYTM_SAMPLER.md); FX values from the kit's FX block.

## Pool layout (FW 1.70+ kit, decoded size 0xA32)

| | offset | size |
|---|---|---|
| Performance pool | 0x842 | 48 × 4 bytes |
| Scene pool | 0x917 | 48 × 4 bytes |

Entry = `[value, track, parameter id, pad]`; track 0xFF = empty, 0–11 = BD…CB, 12 = FX. Perf value = signed depth;
scene value = absolute 7-bit value. The 48-entry pool matches the manual ("a total of 48 different parameters may be locked
to any of the 12 scenes / performance macros").

Parameter id:
- drum tracks: id `c` = sound value at offset `0x1C + 2c` (0–7 SRC slots named after the machine, 8–15 SMPL, 16–23 FLTR,
  24–31 AMP, 32 ACC, 33–40 LFO). Same ids as pattern p-locks (`AR_PLOCK_TYPE_*`); reproduces every offset RytmSamplerParams
  measured on the hardware, including SUS @0x3E.
- FX: id `i` = kit offset `0x7CA + 2i` (`AR_FX_PLOCK_TYPE_*`: delay 0–7, DOV 8, DEL 9, reverb 10–16, dist 17–19, comp 21–28, LFO 29–36).

## Confidence

- **Evidence:** libanalogrytm `kit.h` field positions + its OS 1.31 bit-diff notes (sample tune +1 → `01 00 08 <pad>` in perf,
  `41 …` in scene); rytm-rs leaves both arrays undecoded. The user's three OS 1.73 KIT 6 dumps hold the empty pattern
  `ff ff 00 ff` × 48 in both pools, aligned exactly at 0x842 / 0x917.
- **Not yet confirmed on this Rytm:** a kit *with* locks has never been read. The decoder refuses (shows a reason, no rows)
  any entry with track > 12 or pad > 11, and any kit that is not 0xA32 bytes, so a wrong guess shows up as "cannot read",
  not as made-up assignments. Two-byte targets (STA, END, LFO DEP, fine TUN) assume the stored value is the MSB.
- Unknown parameter ids show `PARAM #id` with the raw value.

### 2-minute confirmation (next time the Rytm is plugged in)

1. On the Rytm: PERF edit, pad 1, BD track, turn SMPL TUN to +5; FX track, DELAY FDB +20. SCENE edit, pad 2, SD track, FLTR FRQ to any value.
2. In the app: PADS › PERF: pad 1 badge = 2, rows `BD SMPL TUN +5`, `FX DELAY FDB +20`; PADS › SCNE: pad 2 badge = 1, `SD FLTR FRQ` = the value set.
3. Change scene on the Rytm: the blue pad in PADS › SCNE must follow it (confirms @0x9D8).
4. Compare each pad's badge with the LOCKS count on the Rytm's edit screen. Undo the test locks (or don't save the kit).

## CHRO / PLAY

- CHRO: MIDI notes 36–47 (middle octave of the 48 chromatic variations, manual 8.6) on the chosen track's channel; Option-click
  a pad picks the track (also monitors it, as before). Needs chromatic play enabled in the Sound's settings. Untested on hardware.
- CHRO range: pad n plays base + n on the AUTO channel; base starts at 36 (C3), stored in UserDefaults `rytmChromaticBase`.
  Scroll over a pad = ±4 (one pad row, like the Rytm's ARROW keys), Shift-scroll = ±1, clamped to 12–48 so all 12 pads
  stay inside 12–59 (`RytmChromatic`). One event moves at most one step: a wheel notch = 1 step whatever its accelerated
  delta, a trackpad needs ~24 pt, momentum is ignored, a reversal or hitting either end drops banked scroll
  (`rytmChromaticScrollAccumulate`). Only the pad notes change; no Sound parameter is sent. Pads are labelled with their
  note names; the row beside the mode keys shows the range. `rytmChromaticLED` colours each pad by its own note's octave
  (manual 7.1.3): dark blue, violet, the calibrated turquoise middle octave, yellow; a window straddling two octaves shows
  both. Dark blue / violet / yellow are the pad-modes draft colours (Backups/pre-pad-modes), not yet filmed.
- PLAY: `RytmMixerLink.playPad` (C4 on the track channel), as before v61.
