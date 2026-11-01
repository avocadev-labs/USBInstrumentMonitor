# RYTM › SOUND parameter inventory (Analog Rytm MKII, OS 1.73)

Main views: **PADS | SOUND | REC | MIXR** (SOUND was SMPL until 2026-10-31, Rytm.app CFBundleVersion 62).
SOUND pages: **TRIG | SRC | SMPL | FLTR | AMP | LFO**, then a separate group **SAMPLING · LIBRARY · FX**.
The selected page is stored in UserDefaults `rytmSoundTab`; it is migrated once from the old `rytmSmplTab` (+1). The TRIG block is stored in `rytmSoundTrigBlock`.

Sources:
- Manual OS 1.74 text (`Backups/pre-pad-modes/Analog-Rytm-MKII-Manual-OS1.74.txt`): 11.4 RETRIG, 11.7 TRIG MENU, 11.8 TRIGS SETUP, App A p77–80, App B p81–84, App C p85–95, App D p96–109.
- libanalogrytm `SDK/sound.h`, `kit.h`, `pattern.h`, `settings.h`, `global.h`.
- rytm-rs 0.1.3 for display ranges, pattern-track defaults and trig-flag bits.
- Measurements on the user's Rytm from 2026-10-31 (see RYTM_SAMPLER.md).

Columns:
- **Scope:** S = track Sound (kit work buffer), K = kit, P = pattern work buffer (track block), FX = the kit's FX track, G = settings/global.
- **Read:** where the shown value comes from.
- **Status:** ✅ measured on hardware · ☑️ documented, write checked live by read-back (not yet measured) · 🔒 locked (shown only, or hidden) · ✋ machine only.

## TRIG — what note trigs do (P, plus RETRIG in K). NOT sound parameters.
Read from the pattern work buffer: request 0x6A, dump 0x5A, OS 1.70+ layout `0x332D` bytes. Track n's block starts at `0x04 + n·0x281`; offsets below are relative to that block.
The pattern is polled only while TRIG is open. All values are ☑️: documented, not yet measured on hardware, and every write is checked by read-back.

| Block | Param | Range | CC / NRPN | Read | Status |
|---|---|---|---|---|---|
| TRIG | NOT | −24…+24 (60 = 0) | CC 3 / 3:0 | +0x230 low 7 bits | ☑️ |
| TRIG | VEL | 1–127 | CC 4 / 3:1 | +0x231 | ☑️ |
| TRIG | LEN | 0.125…128 steps, INF | CC 5 / 3:2 | +0x232 (note-length code) | ☑️ |
| TRIG | PRB | 0–100 % | none documented | +0x278 | 🔒 read only |
| TRIG | SYN / SMP / ENV / LFO | OFF/ON | CC 11–14 / 3:3–6 | word +0x233 (big-endian), bits 0x0080 / 0x0100 / 0x0200 / 0x0400 | ☑️ |
| EUCLID | PL1 / PL2 | 0–64 | CC 86 / 87 | +0x27A / +0x27B | ☑️ |
| EUCLID | LEN | 1–64 (ADVANCED scale) | none | +0x235 | 🔒 read only |
| EUCLID | EUC | OFF/ON | CC 117 | +0x279 bit 7 | ☑️ |
| EUCLID | RO1 / RO2 / TRO | 0–126 (63 = 0) | CC 89 / 90 / 91 | +0x27C / +0x27D / +0x27E | ☑️ |
| EUCLID | OP | OR XOR AND SUB | CC 88 | no known field | 🔒 locked |
| RETRIG · SETUP | RTG / RLEN / RVEL | 1/1…1/80 · 0.125…INF · −128…+127 | none | kit 0x9DF + 4n (+0 / +1 / +2) | 🔒 read only |
| RETRIG · SETUP | ALW (always on) | OFF/ON | none | kit word 0x9DD, bit n | 🔒 read only |
| RETRIG · SETUP | SPD / MIDI (TRK SEND MIDI) | 2X…1/8X · OFF/ON | none | +0x277 bits 0–2 / bit 7 | 🔒 read only |
| RETRIG · SETUP | TQN / GQN | 0–127 | none | +0x236 / pattern 0x3229 | 🔒 read only |

Per-step sequencer data is shown only as a count of the track's p-lock lanes and steps. This covers per-step NOT/VEL/LEN/PRB, TRC, micro timing, retrig, accent/swing/slide, sound locks and p-locks. The Rytm has no MIDI command to edit any of it.

## SRC — the machine (S)
| Param | Range | MIDI | Read | Status |
|---|---|---|---|---|
| MACHINE | machines allowed for the track (App D) | CC 15 / NRPN 1:103 | kit dump @0x7C | ✅ (CB, BT measured; the Rytm ignores ids the track can't load) |
| 8 machine params | 0–127; TUN 64 = 0; lists for WAV/TYP/POL… | CC 16–23 / NRPN 1:0–7 in the machine's **own** order | kit dump sound +0x1C + 2·slot | ✅ for SY DUAL VCO, UT NOISE, RS HARD, CP, XT, CH, CY, CB; others ☑️ joined by name; BD PLASTIC slots 4–8 🔒 (manual table is a copy of SILKY's) |

The manual's App C.8 order differs from sound.h for 13 machines. The app uses the sound.h order, and measurements agree wherever they were taken.
BD HARD slot 6 is **SNP** (the App C label "SwpDepth" is wrong; fixed in v59).

## SMPL — sample playback (S)
| Param | Range | CC | NRPN | Read | Status |
|---|---|---|---|---|---|
| TUN | −24…+24 | 24 | 1:8 | @0x2C | ✅ |
| FIN | −64…+63 | 25 | 1:9 | @0x2E | ✅ |
| BR | 0–127 | 26 | 1:10 | @0x32 | ✅ |
| SMP (slot) | OFF, 1–127 | 27 | 1:11 | @0x30 | ✅ |
| STA | 0–120.00 | 28 (coarse) | 1:12 (14-bit) | @0x34 | ✅ (odd LSBs not settable) |
| END | 0–120.00; END < STA = reverse | 29 | 1:13 (14-bit) | @0x36 | ✅ (shown as FWD/REV) |
| LOP | OFF/ON | 30 | 1:14 | @0x38 | ✅ |
| LEV | 0–127 | 31 | 1:15 | @0x3A | ✅ |

Waveform (SMPL page only):
- **RYTM +DRIVE** = PCM read from the machine.
- **LOCAL FILE** = a file you linked, labelled as local, with a length check.
- PREVIEW plays on the Mac. PLAY ON RYTM sends note 36.

## FLTR (S) — CC 70–77 / NRPN 1:16–23, all ✅
ATK 70 · DEC 71 · SUS 72 · REL 73 · FRQ 74 · RES 75 · TYP 76 (LP2 LP1 BP HP1 HP2 BS PK) · ENV 77 (−64…+63).
The dump stores SUS before DEC; this is handled.

## AMP (S) — CC 78–83, 10, 7 / NRPN 1:24–31, all ✅
ATK 78 · HLD 79 · DEC 80 (127 = INF) · OVR 81 · DEL send 82 · REV send 83 · PAN 10 · VOL 7.

| Menu-only SOUND SETTINGS | Read | MIDI | Status |
|---|---|---|---|
| ACCENT level | @0x5C | none | 🔒 shown read-only |
| CHROMATIC / ENV RESET / VEL TO VOL / LEGACY FX SEND | mode flags @0x7D (bits 4–5 / 1 / 6 / 2) | none | 🔒 shown read-only (bit map from libanalogrytm, not measured) |
| VELOCITY MOD, AFTERTOUCH (4 targets each) | @0x8E–0x9D | none | ✋ not shown |

## LFO (S) — CC 102–109 / NRPN 1:32–39, all ✅
SPD (±) · MUL (×1…×2K, .1….2K) · FAD (±) · DST (CC value = **index**; the dump code differs, both tables measured) · WAV (TRI SIN SQR SAW EXP RMP RND) · SPH 0–127 · MOD (FRE TRG HLD ONE HLF) · DEP −128.00…+127.98 (14-bit).

## SAMPLING — the global sampler (G, settings dump)
| Param | Range | Write | Read | Status |
|---|---|---|---|---|
| SRC | AUD L+R, L, R, BD, SD, RS/CP, BT, LT, MT/HT, CH/OH, CY/CB, MAIN, USB L, USB R, USB L+R | verified settings writer | @0x1C | ☑️ (read ✅) |
| THR | 0–127 | settings writer | @0x1D | ☑️ |
| MON | OFF/ON | settings writer | @0x1E | ☑️ (read ✅). It does nothing for an internal track or MAIN source unless that track is off MAIN. |
| RLEN | 1, 2, 4 … 128 steps, MAX (33 s) | settings writer | @0x820 | ☑️ |
| ARM / REC / STOP / TRIM / PREVIEW / SAVE / ASSIGN | — | **no MIDI command** | — | ✋ key combos listed on the tab |

The Monitor column's INPUT MONITOR and SRC keys stay where they are. They are the same settings through the same single writer, kept for the monitoring workflow.

## LIBRARY
| Item | How | Status |
|---|---|---|
| Project slots (127, 64 MB) | settings slot table + +Drive SysEx 0x10 names/PCM | ✅ read |
| Assign slot → track | SMP CC 27 | ✅ |
| +Drive browser | SysEx 0x10 list/read | ✅ read only |
| Load a +Drive file into a slot, sample upload | no command (Transfer / C6 / machine) | ✋ PREPARE FILES + OPEN TRANSFER |
| Sound Pool (128) and +Drive Sound library (4096) | machine only | ✋ |

## FX — the kit's FX track (FX channel = global @0x18; NRPN MSB 2; kit dump 0x7CA–0x813)
| Block | Params (CC) | Status |
|---|---|---|
| DELAY | TIM 16 · X 17 · WID 18 (±) · FDB 19 · HPF 20 · LPF 21 · REV 22 · VOL 23 | ☑️ |
| REVERB | PRE 24 · DEC 25 · FRQ 26 · GAI 27 · HPF 28 · LPF 29 · VOL **31** (CC 30 unused) | ☑️ |
| DIST | AMT 70 · SYM 71 (±) · REV pre/post 77 | ☑️ |
| DIST | DOV 72 · DEL pre/post 76 | 🔒 hidden: dump bytes 0x7DA / 0x7DC are marked "?" in libanalogrytm |
| COMP | THR 78 · ATK 79 (0.03…30 ms) · REL 80 (0.1…2 s, A1, A2) · MUP 81 · RAT 82 (1:2 1:4 1:8 MAX) · SEQ 83 (OFF LPF HPF HIT) · MIX 84 · VOL 85 | ☑️ |
| FX LFO | SPD MUL FAD DST WAV SPH MOD DEP | 🔒 read-only: the manual documents **no CC/NRPN** |

## Track selection
- No MIDI message selects the active track (manual: [TRK]+[PAD], AUTO TRK SWITCH).
- The app reads settings @0x06 and writes it through the verified settings writer. This is unverified on hardware (RYTM_SAMPLER.md).
- Every tab follows the app's selected track. FX follows no track.

## First hardware check (≈3 min, needs the FX channel set on the Rytm)
1. On FX › DELAY, turn TIM. The dot should go white, and the delay time on the machine should change. Repeat on one knob each of REVERB, DIST and COMP.
2. If any dot stays red, its CC or offset is wrong. Note which one.
3. Set DOV and DEL on the machine, then compare kit dump bytes 0x7DA / 0x7DC to unlock them.
