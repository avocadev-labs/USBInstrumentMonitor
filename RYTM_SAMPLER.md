# RYTM › SAMPLER

Per-track sound editor inside the RYTM panel (PADS | SMPL | REC | MIXR), v58, 2026-10-31. Since v59 the tabs are
SRC | SAMPLE | FILTER | AMP | LFO | SAMPLING | LIBRARY (slots | +DRIVE) | FX; waveform only on SAMPLE. Full parameter
inventory with MIDI method, read-back and status: `RYTM_SMPL_INVENTORY.md`. FX tables: `RytmFXParams.swift`.
Files: `RytmSamplerParams.swift` (tables, encode/decode, self-test), `RytmSamplerLink.swift` (MIDI),
`RytmSamplerViews.swift` (knob, waveform, file prep), `RytmSamplerWorkspace.swift` (the view).

## How it talks to the Rytm

- **Writes:** CC on the track's MIDI channel; two-byte values (STA, END, LFO DEP, fine TUN/DET/OSC) as
  NRPN 1:n with data LSB. Knob drags are coalesced: every 20 ms only the latest value per parameter goes out.
- **Reads:** kit work-buffer dump (`ar_kit_request_x`, reply 0x58) once a second while the view is open,
  plus one 0.45 s after the last edit. Settings dump every 3 s (sampler SRC/THR/MON/RLEN, slot table).
  The Rytm's own knob moves (PARAM OUTPUT = CC or NRPN) show immediately until the next dump.
- **Value dot:** white = read from the Rytm, orange = sent and not yet seen, red = still different after 1.6 s.
- **Echo guard:** an incoming CC for a parameter the Mac sent in the last 0.3 s is ignored.
- **Never sent:** kit, sound or sample dumps. Machine changes (CC 15) and settings writes ask or verify first.
  Sampler THR/RLEN/SRC/MON go through `RytmMixerLink`'s verified settings writer (one writer, no races).

## Measured on the user's Rytm MKII (OS 1.73), 2026-10-31

All edits were nudge → read back → restore; the kit was byte-identical to its backup afterwards, except
two sub-LSB bits on SD noted below. Backups: `~/Library/Application Support/USB Instrument Monitor/Backups/Rytm-kit-workbuffer-*.syx`.

- Global: auto channel 14, **BD track channel OFF**, SD–CB = ch 2–12, FX ch 13, PARAM RECEIVE on,
  PARAM OUTPUT = CC, MUTE DEST = INT+EXT. BD cannot be edited until it gets a channel on the machine.
- A CC needs ~0.3 s before it appears in the kit dump.
- Manual appendix C is right about **CC 26 = BR, CC 27 = SMP slot** and **CC 71 = filter DEC, 72 = SUS**
  (libanalogrytm's LFO-destination names swap DEC/SUS).
- Two-byte values: dump low byte = NRPN data LSB × 2, so odd low bytes cannot be set over MIDI.
- **CC 105 (LFO DEST) is an index, not the dump code** (CC 9 → SYN 1 = code 0, CC 25 → FLT ENV = 23,
  CC 0 → NONE = 41). Full table: `rytmLFODestinationCodes`, measured twice in both directions.
- **CC 15 = machine id**; ids the track may not load are ignored (CB ignored 0–10; BT only took 7).
- **SRC page: CC order ≠ dump slot order** for some machines. It was joined by name (SDK slot list ×
  manual C.8) and measured for SY DUAL VCO, UT NOISE, RS HARD, CP, XT, CH, CY, CB. BD PLASTIC's manual
  table copies BD SILKY, so its slots 4–8 are disabled. CB PW1/PW2 = CC 20/21 (measured; manual omits them).
- Identity CC → value curves: TUN (raw 40–88 = ±24), FIN, BR, SMP, STA (0–120), END (clamps at 120),
  LOP, LEV, all FLT/AMP, LFO SPD/MUL/FAD/WAV/SPH/MOD/DEP MSB.
- Settings slot table: 16 bytes per slot from 0x1F; the sound's 0x7E holds the same 16 bytes. Bytes 8–11
  look like the size in bytes (inferred 16-bit mono 48 kHz: 192 080 B ≈ 2.00 s). Sample names are not in it.

## Not possible over MIDI (so there are no buttons for it)

- Sampling REC / ARM / STOP: front panel only. The SAMPLING page edits SRC, MON, THR and RLEN, which are
  confirmed by readback; RECORDER records the Rytm on the Mac via Overbridge.
- Sample audio and names are not in any kit / sound / settings dump; they come from the +Drive (below).
- Sending samples: MIDI SDS only goes to +Drive INCOMING via C6. SAMPLER converts files to 16-bit 48 kHz mono
  in `Hardware/Analog Rytm Backup/Rytm Samples To Transfer` and opens Elektron Transfer.

## Sample names, waveforms and audio: the +Drive (2026-10-31)

Files: `RytmDriveProtocol.swift` (framing, parsing, self-test), `RytmDriveLink.swift` (one serial request queue, own
CoreMIDI client, cache). Same class-compliant USB-MIDI port as everything else; Overbridge is not involved.

- **Protocol:** Elektron transfer SysEx `F0 00 20 3C 10 00 <7-bit packed> F7`; payload `[seq(2), 0, 0, cmd, args]`,
  reply `[its seq(2), echoed seq(2), cmd|0x80, …]`. Read commands only: 0x01 ping (Rytm MKII = id 16), 0x10 list,
  0x23 path from hash+size, 0x30 / 0x32 / 0x31 open / read 8 KiB block / close. Written from the protocol description,
  not from Elektroid (GPL).
- **Slot → file (measured, 38/38 slots):** settings slot entry bytes 4–7 = the +Drive file hash, bytes 8–11 = file size
  + 16. 0x23 with (hash, size − 16) returns the path, e.g. `/recorded/REC0004`.
- **File format (measured):** 64-byte header (`type, stereo, -, -, PCM bytes u32, rate u32, loop start, loop end,
  loop type 0x7F = none`), then 16-bit **big-endian** PCM. PCM bytes = slot size − 80 (the old "length matches slot"
  check assumed slot size and never matched).
- **Speed:** 244 KB/s with no pause between blocks (3 MB in 12.7 s), 0 retries.
- SAMPLER shows the slot's real waveform from the downloaded PCM, STA/END over it, PREVIEW plays it on the Mac.
  LIBRARY lists +Drive names per slot; +DRIVE browses folders read-only. Cache: `~/Library/Caches/USB Instrument
  Monitor/Rytm Drive/<HASH>-<size>.wav`.
- **Never while Elektron Transfer is open** (it owns the same SysEx channel; the link refuses and says so).
  Overbridge Engine streaming audio at the same time was fine.
- Not possible this way: loading a +Drive file into a project slot (no such command; done on the machine or via
  Transfer), and anything Overbridge's own vendor USB channel provides (its plugin uses `UpdateSampleFs*Async`
  messages over the Elektron DriverKit interface, undocumented).

## Not verified on hardware yet

Incoming knob feedback (turn a knob on the Rytm while SAMPLER is open), CC 15 on the BD/SD/RS/CP tracks,
THR/RLEN writes through the settings writer, the live 4-key header layout. The +Drive link class end-to-end inside the app (the probe that
verified the protocol ran outside it; the Rytm went offline before the in-app run).

## Selected-track sync (2026-10-31, NOT verified on hardware)
- Elektron's MIDI spec has no track-select message; notes/CCs on the AUTO channel play the active track but never change it.
- libanalogrytm settings dump `selected_track` @0x06 (+ duplicate @0x07): read by the 2 s settings poll (Rytm → Mac).
- Mac → Rytm = the verified settings writer patching @0x06/0x07; shown as selected on the Rytm only after read-back.
  One unconfirmed write turns Mac → Rytm sync off until reconnect (`trackWriteDisabled`). 2-min check: Shift-click a pad,
  watch the Rytm's track LED; then pick a track on the machine → the app's red pad follows within 2 s.
