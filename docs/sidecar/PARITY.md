# Sidecar web UI ↔ Rytm.app SDCR parity audit

Audited 2026-11-13 against Sidecar **0.4.4 (05c4818)**, the page served at http://169.254.61.60 / http://sidecar.local.
Reference: `UI_INVENTORY.md` (every control of the 12 web tabs, IDs `G.n` / `Tn.m`) and `API.md` (endpoints), both
extracted from the page source and read-only GETs against the live Pi.

**Native app audited:** the SDCR view of Rytm.app (USB Instrument Monitor repo), stack
`sidecar-tab` (#3) → `sidecar-alerts` (#4) → `sidecar-send` (#5) → `sidecar-webpage` (#6) → `sidecar-parity`;
installed build v72. Sources: `SidecarModel.swift`, `SidecarLink.swift`, `SidecarPanel.swift`, `SidecarAlerts.swift`,
`SidecarSend.swift`, `SidecarWebPage.swift`. SDCR is one view in the menu-bar popover: a status strip, three LCD
screens (STREAM / TRACKS / CARD) and four keys (PAIR, WEB PAGE, SEND). The separate browser project SidecarWeb is
**not** counted here (the brief excludes a web view).

Status words
- **Implemented** — the control exists natively and its code path matches the Pi page's protocol.
- **Partial** — some of the feature exists (named what is missing).
- **Missing** — nothing in the native app.
- **Unverified** — native code exists but was not exercised on the device (most need pairing or a controlled test).

Verification limits of this audit: the Mac was never paired with the Pi, so **no gated call** (everything except
`/status`, `/health`, `/log`, `/pair/*`) has run from the app. The Pi went offline (no ping, no mDNS) at the end of the
audit, so the last fixes are checked by self-test only. No settings, network, USB, storage or firmware action was
sent.

## Summary

| Area | Web controls (approx.) | Implemented | Partial | Unverified | Missing |
|---|---|---|---|---|---|
| Global / connection / pairing | 9 | 2 | 4 | 1 | 2 |
| 1 Status (tiles, Wi-Fi, access, bridge, SD test, storage) | 40 | 2 | 5 | 0 | 33 |
| 2 Sound / USB / sequencer / display | 15 + per-track rows | 0 | 0 | 0 | all |
| 3 Send FX / Master FX | 15 + per-slot params | 0 | 1 | 0 | all but FX type text |
| 4 LFO (×8) | 80 | 0 | 0 | 0 | all |
| 5 Record / takes / sampler / auto-sampler | 30 + 25 channels | 0 | 1 | 0 | all but the REC state text |
| 6 User machines | 12 | 0 | 0 | 0 | all |
| 7 Pool | 16 | 0 | 1 | 1 | 14 |
| 8 Presets | 8 | 0 | 0 | 0 | all |
| 9 Projects / backups | 15 | 0 | 0 | 0 | all |
| 10 Files (incl. requested bulk delete) | 19 + bulk | 0 | 2 | 2 | 15 + bulk delete |
| 11 Log / console | 5 | 0 | 0 | 0 | all |
| 12 About | 9 fields | 0 | 1 | 0 | 8 |

**Coverage today: a status glance, pairing, one-way file send with POOL add, and alerts. Roughly 5 % of the web
UI's controls.** Everything else in the table below is missing.

## Bugs found and fixed during the audit (branch `sidecar-parity`, e433aa4)

| Bug | Evidence | Fix |
|---|---|---|
| ~~CARD screen FREE always "–"~~ — **retracted** | the "no `stor` in /status" finding came from a field walk cut off by `head -150`; API.md lists `stor` among the /status keys and the #3 sample (from a live decode) had `stor.vols`. Not re-checked: the Pi went offline. | `card` still prefers `stor.vols`; the `rec.freeMB/totalMB` fallback (59670/60890 MB seen live) only applies when `stor` is absent — harmless either way |
| VOICES labelled `machines[]` in the wrong voice order (BD SD RS BT … instead of BD BT SD LT CH MT CY RS) | inventory T4.1 voice order; live `machines` had WAVE at index 3 | replaced by TRACKS: the 12 tracks from `src[].m` (the page's SRC chips, T1.D3) |
| (earlier, #5) POOL add sent `pool=…` as a form key | API.md §9: `/cmd` takes one field `c` | `c=<line>` (13b5037) |

## Feature-by-feature table

### Global, connection, pairing

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Header host · IP · uptime, online dot (G.1) | SDCR strip + menu-bar dot | Partial | strip shows version, IP, uptime, paired; no hostname (`status.host`) | — |
| Boxes row: Rytm/Digitakt/A4 chips (G.2) | — | Missing | `boxes[]` not decoded | — |
| 12 tabs (G.3) | SDCR single view | Missing | no section navigation; a popover cannot hold 12 dense tabs | needs a Sidecar window |
| Pairing code entry, 8 digits (G.4.1/G.4.3) | SDCR › PAIR | Unverified | `SidecarLink.pair`; code length checked; never paired with the device | needs the code shown on the Rytm |
| "remember this device" choice (G.4.2) | PAIR | Partial | always remembers (Keychain); no "this visit only" | — |
| "Show it on the Rytm" (G.4.4) | — | Missing | no `/pair/show` | — |
| Resume remembered pairing, drop stale (G.4) | SidecarLink.resume | Implemented | code path matches `/pair/resume`, `stale` forgets | unverified on device |
| Wait/retry message `error (try again in N s)` | — | Missing | `wait` ignored | — |
| `/time` after pairing (G.4) | — | Missing | clock not set after pairing | — |
| Transport: ≤2 in flight, 503 retry, not-paired header (G.5) | SidecarLink | Partial | header detection ✓; no in-flight limit, no 503 retry | — |
| Host discovery cable ⇄ sidecar.local | SidecarLink.tryOtherHost | Implemented | alternates on every failed poll | — |
| Manual host entry | — | Missing | `sidecarHost` default read, no UI | — |
| Reconnection after device / network change | SidecarLink + SidecarWatch | Implemented | polls from launch, flips host, re-resumes; disconnect alert | — |
| Opening the app writes nothing | SidecarWatch / Panel | Implemented | only GET `/status`, `/health` and POST `/pair/resume` (session only, no setting) — by code reading | — |
| Loading / empty / offline / busy / timeout / error states | SDCR | Partial | OFFLINE screen + strip; no busy (503) or timeout distinction | — |

### 1. Status and connection

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| CPU cores c1/c2/c3, block/pass max, MHz, voice budget (T1.D2) | STREAM screen | Partial | MHz + per-core load from `idle.asleepPct` (a different measure than the page's log line); no block/pass/budget | log tail needed |
| FIFO min..max, target (T1.D2) | — | Missing | `fifoTarget` not decoded; min/max are in the log | log tail |
| Underruns, restart, streams (T1.D2) | menu-bar dot / alerts only | Partial | growth drives alerts; count never displayed; restart/streams not decoded | — |
| Overbridge streaming, IN rate, gap, lost, link (T1.D2) | STREAM "OB OK/STOP" | Partial | `streaming` only | log tail |
| Rytm attached, Overbridge / USB MIDI (T1.D2) | — | Missing | `rytmMidi` decoded, not shown | — |
| USB-C gadget, computer audio, alt/late (T1.D2) | — | Missing | `gadget`, `usbHost`, `mac` not decoded | — |
| Temperature, clock lowered, warning (T1.D2) | STREAM TEMP + alerts | Partial | temp + hot alert; no `clockLow` | — |
| Power ok/weak, under-voltage now/boot, throttled (T1.D2, T1.D1) | alerts | Partial | `uvNow`, `throttledNow` alert; no display, no `warn` banner | — |
| Web request statistics (T1.D2) | — | Missing | `web.*` not decoded | — |
| Machine on each of the 12 tracks (T1.D3) | TRACKS screen | Implemented | `src[].m`, 12 tracks (fixed in this audit) | live decode unverified (Pi offline) |
| Wi-Fi summary (T1.1) | CARD › WIFI | Partial | on/connected from `status.wifi`; no SSID/IP/stored/cmdline/last join | — |
| Wi-Fi on/off, scan, network select, SSID, password + show, open, connect & save, forget, fallback follow (T1.2–T1.9) | — | Missing | no `/wifi/*` calls | changing network needs a controlled test |
| Pairing gate state, this device (T1.10, T1.11) | — | Missing | no `/pair/status` | — |
| Forget this device / every device (T1.12, T1.13) | — | Missing | no `/pair/forget`, `/pair/revoke` | — |
| MIDI bridge state, traffic, token + copy, on/off, OS-upgrade and +Drive session permissions (T1.14–T1.20) | — | Missing | no `/midibridge*` | permissions are risky: controlled test |
| SD speed test verdict, measured, run, cancel, progress (T1.21–T1.24) | — | Missing | no `sdtest` | disruptive: never run in the audit |
| Volumes, library counts/dups/missing, bench, cancel, eject, result (T1.25–T1.31) | CARD › FREE | Partial | free/total of the first volume only; no library (895 files / 441 dups / 24 missing live), no bench/eject | bench/eject need a controlled test |

### 2. Sound, USB and sequencer

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| MIDI notes on/off (T2.1) | — | Missing | — | — |
| Output Main / Tracks (T2.2) | — | Missing | — | — |
| IN L/R: Inputs / FX return + feedback warning (T2.3) | — | Missing | — | — |
| Computer audio on/off (T2.4) | — | Missing | — | — |
| USB-C Class compliant / Overbridge + confirm (T2.5) | — | Missing | — | USB change: controlled test |
| Voice + machine (plaits juno daisy dsps dd fm) + Set (T2.6) | — | Missing | (page leaves WAVE blank; native should show it) | — |
| Drone target + on/off (T2.7) | — | Missing | — | — |
| FIFO target (T2.8) | — | Missing | — | — |
| Poly per seq track: voices/AUTO, allocation, unison, detune, spread; instances (T2.9, T2.10) | — | Missing | `poly[]` empty on the live project | needs a seq track |
| Pattern key, scale, quant, seed, FREE (T2.11) | — | Missing | — | — |
| Track speed, direction, random notes, SEED MOD (T2.12) | — | Missing | — | needs a seq track |
| Step editor: ratchet/arp mode, count, rate, vel curve, pitch, octaves, gate, 2 FX columns, random, lock P + cond, slide (T2.13) | — | Missing | — | — |
| Screensaver, brightness (T2.14, T2.15) | — | Missing | — | — |

### 3. Send FX and Master FX

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| FX1/FX2 type, PRE/POST return, 12 send bars (T3.D1) | CARD › FX1/FX2 | Partial | type only; no `post`, no `send[12]` | — |
| Send FX types/params | n/a | n/a | the web page has **no** controls for them either: the Rytm kit sets them (T3.D1) | — |
| Kill tails, stats to log (T3.1, T3.2) | — | Missing | — | — |
| Master FX on/bypass, SRC RET/MIX, LEV, STEM TRIM (T3.3–T3.6) | — | Missing | — | — |
| 4 slots: type (17 types), P1..P4 with device labels, MIX, AMP pair (T3.7–T3.13) | — | Missing | — | — |
| Stats, clear chain (T3.14, T3.15) | — | Missing | (page clears without confirm; native should confirm) | — |
| Limiter reduction (T3.D2) | — | Missing | — | — |
| RET-vs-Rytm-mix limitation text (T3.D3) | — | Missing | — | — |
| POST EQ, insert chains, OUT routes (console only, Appendix B) | — | Missing | not in the web UI either | beyond parity |

### 4. LFOs (×8)

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Target (OFF, V1–V8, FX1/2, I1–I8, B1–B3, O1–O8) and parameter lists (T4.1, T4.2) | — | Missing | — | — |
| Waves SINE TRI SAW+ SAW- SQR S&H RND DESIGN (T4.3) | — | Missing | — | — |
| Free / Clock rate with Hz / note values (T4.4, T4.5) | — | Missing | — | — |
| Retrig Free/Trig/Play, signed depth (T4.6, T4.7) | — | Missing | — | — |
| Design canvas, HOLD/RAMP/SMTH brush, ramp/tri/steps/rnd generators (T4.8–T4.10) | — | Missing | — | — |
| Per-kit persistence + parameter restore (device side) | — | n/a | Sidecar does it; the app only has to reflect `lfo.kit` | — |

### 5. Recording, sampling, auto-sampler

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Record / Arm / Disarm / Stop, Manual vs Arm-on-PLAY (T5.1, T5.2) | — | Missing | — | recording test needs hardware |
| Elapsed, state, free/remaining, warnings, card stats (T5.D1–T5.D4) | CARD › REC | Partial | idle / take name only | — |
| 16 / 24-bit, destination, take name (T5.3–T5.5) | — | Missing | — | — |
| 25 channels, all/none, meters, selection load (T5.6–T5.8, T5.D5) | — | Missing | — | — |
| Takes list, sort, refresh, per-channel play, stop, download, delete (T5.9–T5.15) | — | Missing | — | — |
| Sampler source, start, threshold, bars, slices, arm, stop, state (T5.16–T5.22) | — | Missing | — | — |
| Auto-sampler source formats, notes, velocities, hold, release, name, start, cancel, progress (T5.23–T5.30) | — | Missing | — | — |

### 6. User machines

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Rescan, upload .rmp (T6.1, T6.2) | — | Missing | (SEND only takes WAV/AIFF) | — |
| U1–U5 assign/clear, states, source line, errors (T6.3–T6.7) | — | Missing | — | — |
| Start this project empty, export/import slot list (T6.8–T6.10) | — | Missing | — | — |
| Packages table, delete, memory bars, fit summary (T6.11, T6.12, T6.D3, T6.D4) | — | Missing | — | no packages on the card to test |

### 7. Pool

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Lists SMP / WT / INST, JUNO / FM views (T7.1, T7.13–T7.16) | — | Missing | — | — |
| Banks A–H, `shown` bank (T7.2) | SEND dialog bank | Partial | bank only chooses where SEND adds | — |
| RAM, lock banner, count (T7.D2–T7.D4) | — | Missing | — | — |
| Rows table: row, name, state, size, played, now (T7.8) | — | Missing | — | — |
| Select unused / none, unload selected, undo, accept, replace + picker, per-row unload (T7.3–T7.12) | — | Missing | — | — |
| First-free-row add (`pool=K:add`) | SEND › POOL | Unverified | `c=` body fixed; outcome only in the log, which the app does not read | pairing |
| "unused can't see p-locks not yet played" warning (T7.3) | — | Missing | — | — |

### 8. Presets

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| JUNO list rename / up / delete, save current with name (T8.1, T8.2) | — | Missing | — | — |
| 6-OP FM list, add current ROM voice (T8.3, T8.4) | — | Missing | — | — |
| User-machine presets list, save, rename, delete (T8.5–T8.8) | — | Missing | — | needs a user machine |

### 9. Projects and backups

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Projects table, include unused takes, refresh (T9.1–T9.3) | — | Missing | — | — |
| Download bundle, to card, attach Rytm file, delete to trash (T9.4–T9.7) | — | Missing | — | — |
| Job progress, cancel, I/O waits (T9.D1, T9.8) | — | Missing | — | — |
| Import: file/drop, verify, slot, name, machines, replace, summary, finish (T9.9–T9.12) | — | Missing | — | replacing a project: controlled test |
| USB stick list / eject; export to stick disabled (T9.13) | — | Missing | must state "export to a stick is not in this Sidecar version" | — |
| Trash list, restore, remove, empty (T9.14, T9.15) | — | Missing | — | — |
| "Importing a bundle does not import the Rytm project" note | — | Missing | — | — |

### 10. File manager (incl. the requested bulk delete)

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Go-to shortcuts /, Samples, .rytm, Plugins, Recordings, GRANULAR, WAVETABLES, MULTISAMPLE (T10.1–T10.8) | — | Missing | — | — |
| Free space, breadcrumbs, up, new folder, refresh (T10.D1, T10.9–T10.12) | — | Missing | SEND makes its target folder (`mkdir p=1`) only | — |
| Upload files, chunked, CRC-32, progress (T10.13, T10.U) | SEND key + Finder drop | Unverified | `SidecarSender`: 48 KB multipart, CRC-32 (self-test), ok/done; never sent to the Pi | pairing |
| Recursive folder upload (T10.14) | SEND | Partial | a folder gives its own audio files only, not sub-folders | — |
| 409 resume, 503/network retry, `.part` cleanup, Retry failed (T10.U) | — | Missing | SEND stops at the first refusal of a file | — |
| Junk skip .DS_Store / ._* (T10.U) | SEND | Implemented | `skipsHiddenFiles` + audio extension filter | — |
| Show hidden, sort name/date, sizes (T10.16–T10.18) | — | Missing | — | — |
| Download, rename, delete (T10.18) | — | Missing | — | — |
| +SMP / +WT / +INST, Fill bank, bank select (T10.15, T10.18) | SEND › POOL SMP/WT | Partial | +SMP/+WT at upload time; no +INST, no Fill, not for files already on the card | — |
| SFZ / .elmulti (T10.18) | — | Missing | SEND accepts WAV/AIFF only | — |
| Protected boot/backup files and top-level folders (T10.18 `ro`) | — | Missing | no listing yet | — |
| **Requested:** ⌘-click / Shift-click multi-select, select all / none | — | Missing | — | — |
| **Requested:** delete selected in one operation, show count + paths first | — | Missing | Sidecar has no batch delete: it must be one `/fs/del` per entry, reported per entry | — |
| **Requested:** protected files skipped, partial failures reported, list refreshed | — | Missing | — | — |

### 11. Log and console

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Live log (T11.D2), size (T11.D1) | — | Missing | `/log` never read | — |
| Command + Send (T11.1, T11.2) | — | Missing | — | not exercised in the audit by design |
| Hide periodic stats, follow, clear (T11.3–T11.5) | — | Missing | — | — |
| Visible command / connection errors | strip | Partial | connection only | — |

### 12. About

| Web feature (ID) | Native location | Status | Evidence | Blocker |
|---|---|---|---|---|
| Version (commit, dirty), host, IP, uptime, link, USB-C, build date, Circle, web stats (T12.D1) | SDCR strip | Partial | version, IP, uptime only; `commit`, `build`, `circle`, `gadget`, `link`, `web` all in /status, not decoded | — |

### Requested app-wide requirements

| Requirement | Status | Evidence |
|---|---|---|
| Hostname/IP discovery | Implemented | cable address ⇄ sidecar.local |
| Manual connection | Missing | — |
| Pairing + remembered state | Unverified | Keychain, resume, stale handling; never paired |
| Reconnection after device/network change | Implemented | 2 s poll from launch; dot + alert on loss |
| Sync with changes made on the Rytm | Partial | status poll every 2 s; nothing editable yet to sync |
| Loading/empty/disconnected/busy/timeout/error states | Partial | offline and warning only |
| Opening the app writes nothing to the device | Implemented | by code reading: GET status/health + POST pair/resume |
| Every visible control does its operation | Implemented | PAIR, WEB PAGE, SEND, all real; no placeholders |

## Plan to close the gaps (one PR each, ~150–400 lines, stacked on `sidecar-parity`)

SDCR stays the glance in the popover; full parity needs a native **Sidecar window** (AppKit, sidebar with the 12
sections), opened from SDCR. No web view.

| PR | Scope | Can be verified without risk? |
|---|---|---|
| P1 | `SidecarClient`: ≤2 in flight, 503 retry, `command(c=)`, `/fs/*` text codes, log tail; full `/status` model (all fields above) | yes (self-tests, live GETs) |
| P2 | Sidecar window shell + Status (tiles, SRC, boxes, About, manual host) + Log & console | yes (read-only); console Send unverified by design |
| P3 | Files: browse, shortcuts, hidden/sort, download, rename, delete, **bulk delete** (⌘/⇧-click, ⌘A, confirm with paths, per-entry report, protected skipped), recursive upload with resume/retry, +SMP/+WT/+INST/Fill | listing yes; writes need pairing (test folder only) |
| P4 | Pool + Presets (JUNO/FM lists, index browser, user-machine presets) | listing yes; edits need pairing |
| P5 | Sound + Display + USB-C (with confirms) | settings writes: controlled test |
| P6 | Sequencer: poly, pattern, track, step editor | needs a seq-track project |
| P7 | Master FX + Send FX display + LFOs with the design canvas | writes: controlled test |
| P8 | Record, takes, sampler, auto-sampler | controlled recording test |
| P9 | User machines | needs a .rmp package |
| P10 | Projects / bundles / trash | export safe; import/replace: controlled test |
| P11 | Wi-Fi, pairing access (forget one/all), MIDI bridge, SD test, storage bench/eject | all disruptive: controlled test only |
