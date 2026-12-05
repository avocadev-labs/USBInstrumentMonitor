# Sidecar 0.4.4 web UI: control inventory

Source: `index.html` (the page served by the Pi, 251 KB, build 0.4.4 / 05c4818), read as data. Live read-only GETs
(`/status`, `/health`, `/pair/status`, `/log?since=0`, `/bundle-sw.js`) on 2026-11-13 confirmed the field names.
Endpoint details are in `SidecarWeb/.claude/worktrees/first-version/docs/API.md`; this file covers the UI only.

Conventions
- **`cmd X`** = `POST /cmd` with body `c=X` (a console line, logged locally as `> :X`). Refused when unpaired
  (`X-Sidecar-Pair` header or 401) or by the same-origin check (403; also a 400 for `usbmode=overbridge`).
- **Seg** = a segmented radio group. Sound/Display/Record groups use the *pending* model: the click shows a pending
  state, `/status` must confirm it within 2 s, else it reverts with "no answer from Sidecar, not changed"; a confirmed
  change shows "saved ✓" for 2.5 s; refusals stay 5 s. Arrow keys move and select inside every seg.
- **feat** = `status.boxes[role=host].feat` bitmask: remoteui 1, project 2, kits 4, patterns 8, sendfx 16,
  userslots 32, srcview 64, fxin 128, pools 256. `data-needs=K` hides an element when the bit is clear;
  `data-lacks=K` shows it only when the bit is clear. Live box reports 511 (all bits).
- Every word "Rytm" in the page text and titles is rewritten to the box's short name (Digitakt for id 2, A4 for id 3).
- IDs: `G.n` global, `Tn.m` per tab (tab n in page order). "(display)" marks read-only items.

---

## G. Global (header, tab bar, pairing, transport)

1. **G.1 Header state** (display): dot (green online) + text `<host>.local · <ip> · up h:mm:ss`, or "not reachable",
   or "waiting for the pairing code". Fed by `status.host/ip/uptime`; online = last `/log` or `/status` poll worked.
2. **G.2 Boxes row** (display): one chip per `status.boxes[]` (host first): label (`Rytm`/`Digitakt`/`A4` or `name`,
   with `n` appended when two of a kind), sub-word by role: host "in use", waiting "waiting", listening "no mod heard",
   spare "not used", other "not supported", `on=0` "not connected"; tooltip `<name>: <why>`.
3. **G.3 Tab bar**: 12 links, hash-routed (`#status`, `#sound`, `#sendfx`, `#lfo`, `#record`, `#machines`, `#pool`,
   `#library`, `#project`, `#files`, `#log`, `#about`). Last tab kept in `localStorage["sidecar.tab"]`. Send FX needs
   feat sendfx(16); Pool needs feat pools(256); a hidden tab falls back to Status. Opening a tab triggers its fetch:
   status→`/wifi/status`; sound/lfo→`/status`; machines→`/um`; library→`/lists`+`/um`; pool→`/pool` or `/presets`;
   files→`/fs/ls`; project→`/bundle/projects`,`/bundle/trash`,`/bundle/list`,`/usb/status`,`/bundle/status`;
   record→takes listing; log→scroll to end if following.
4. **G.4 Pairing dialog** (modal; shown whenever unpaired and gate ≠ off, after the first `/pair/status`):
   - **G.4.1 Code** text field, numeric, maxlength 11, placeholder `1234 5678`; whitespace stripped; must be 8 digits
     ("the code is 8 digits"). Enter = Pair.
   - **G.4.2 remember this device** checkbox, default on.
   - **G.4.3 Pair** button → `POST /pair {code, name: navigator.platform, remember: 1|0}`. Answer `{ok, token, client,
     secret, error, wait}`; secret+client stored in `localStorage scPairClient` (8 hex) / `scPairSecret` (32 hex);
     error shows `error (try again in N s)`. Disabled while in flight.
   - **G.4.4 Show it on the Rytm** button (needs feat remoteui) → `POST /pair/show`; answers `{shown}` → "Shown on the
     Rytm (for 30 s ...)", `{wait:N}` → "Wait N s ...", else "Not shown ...". The page also calls it once
     automatically per unpaired episode.
   - (display) message line; origin hint ("This Sidecar already remembers N devices, but this browser is not one of
     them" + the `http://<host>.local` vs IP note) when `/pair/status.clients>0` and no stored secret; RNG self-test
     failure text when `rng:false`; build line from `GET /health` (`Sidecar <version> <commit>[+]`).
   - Behaviour: on load `GET /pair/status`; if a stored secret exists `POST /pair/resume {client, secret}`; `stale:true`
     drops it and asks for the code. While unpaired, `/pair/status` is re-polled every 5 s and all other pollers stop.
     A refusal of the current session reopens the dialog (generation-guarded). After pairing: `POST /time
     {epoch, tz:-offsetMinutes}`.
5. **G.5 Transport rules** (non-visual, needed for parity): token in `X-Sidecar-Auth` on every relative request; at most
   2 requests in flight; 503 retried after 0.3/0.6/1.2 s; `/status` every 1 s (4 s timeout, one at a time); `/log`
   every 0.8 s; pollers pause during uploads and a Wi-Fi join.

---

## T1. Status

Read-only displays
- **T1.D1 Power warning banner**: shown when `status.power.warn` is set: "⚠ <warn> (Wi-Fi and the web page suffer first)."
- **T1.D2 Tiles** (9):
  - CPU (cores 1/2/3): `c1 / c2 / c3 %` from the log's `engine: engine: fifo ...` stats line (`cpu c1 X c2 Y c3 Z`);
    detail `block max N us · pass max N us · <status.cpu.mhz> MHz, voice budget <status.cpu.budgetUs> us`.
  - FIFO: `min..max`, detail `target N frames` (same log line); red when min = 0.
  - Underruns: `status.underruns`; detail `restart <restartUnderruns> · streams <streams> · glitches while playing`.
  - Overbridge: "streaming"/"idle" from `status.streaming`; detail `IN n/s · gap · lost · link <status.link>` from the
    `rytmob:` log line; red when gap or lost ≠ 0.
  - Rytm: "attached"/"not seen" from `streaming||rytmMidi`; detail Overbridge/no stream · USB MIDI/no MIDI.
  - USB-C: `status.gadget` ("sidecar"/"midi"/off); detail "UAC2 12/12 + MIDI", or "no computer on USB-C" when
    `usbHost:false`, or `alt a/b · computer audio on|off · late x/y/z` from the `sidecar: ... alt` log line.
  - Temperature: `status.temp °C`; detail "SoC", `clock lowered to <clockLow> MHz`, warning text when `tempWarn` (red).
  - Power: unknown/ok/"too weak" from `status.power`; detail max current A, under-voltage now/since boot, throttled, note.
  - This page: `web.requests req`; detail `max <maxus> us · <commands> commands · <refused> busy`.
- **T1.D3 Rytm tracks (SRC)** section (needs feat srcview; hidden until some `status.src[t].vb >= 0`): 12 chips in
  Rytm track order BD SD RS CP BT LT MT HT CH OH CY CB, value `src[t].m` (e.g. RYTM, WAVE, `?`), dimmed when RYTM/`?`,
  tooltip `voice byte 0xNN`. Note: RYTM means the Rytm plays the track itself.

### Wi-Fi (data: `GET /wifi/status` every 3 s while on this tab; 1 s while scanning)
1. **T1.1 Network summary** (display, kv): Network (`Wi-Fi · <ssid> · <ip|not connected>` or `Ethernet · <ip>`);
   Wi-Fi (on / "on (from the next start[, on the stored network])" / "off (the chip is up for scans)" / off);
   Stored network (`ssid` + "(open)" or none); `cmdline.txt wifi=<x> (wins over these settings)` when `cmdline≠null`;
   Last join "failed: <reason text>; the previous setting is back" when `join.state=failed`. Reasons: wrong_password,
   not_found, no_dhcp, not_started (mapped to sentences).
2. **T1.2 Wi-Fi On / Off** seg (not the pending model) → `POST /wifi/power {on:1|0}`; message "Wi-Fi on: Refresh scans
   for networks." / "Wi-Fi off from the next start." (+ "Sidecar stays on Wi-Fi until it restarts." when on Wi-Fi).
   Reflects `wifi.on`.
3. **T1.3 Network** select: one option per `networks[]`: `<bars> <🔒|open> <ssid> · <band> GHz` (bars ▂▄▆█ by rssi:
   ≥-55 4, ≥-65 3, ≥-75 2, else 1; tooltip `<rssi> dBm, channel <ch>`), then "Other network…" (`__other`). Empty list:
   "(no networks found: Refresh)" or "(turn Wi-Fi on, then Refresh)". Keeps the user's choice; else preselects the
   stored ssid. Choosing a network ticks/unticks T1.7 from its `secured` flag. Not rebuilt while `scanning`.
4. **T1.4 Refresh** button → `GET /wifi/scan`; message "scanning (5 s)…"; label "Scanning…" + disabled while
   `wifi.scanning`.
5. **T1.5 Name (SSID)** text field, maxlength 32; only visible when "Other network…" is chosen.
6. **T1.6 Password** field (type password, maxlength 64, never pre-filled, cleared after every join attempt);
   hidden when T1.7 is ticked. **T1.6b Show/Hide** toggle button (aria-pressed) switches the field type.
7. **T1.7 open network (no password)** checkbox.
8. **T1.8 Connect and save** → client checks (SSID 1–32 bytes, no control chars; open ⇒ no password; else 8–63
   printable ASCII or 64 hex) → `POST /wifi/join {ssid, open:1|0[, psk]}`. Then follows the restart: polls
   `/wifi/status` every 2 s up to `trialSecs`+120 s with messages "stored: Sidecar restarts on Wi-Fi…", "Sidecar is
   restarting… (N s)", "connecting… N s left before it goes back" (`join.state=trying`, `join.left`), "connected:
   <ssid> · <ip>" (`up`), "not connected: <reason>. The previous setting is back." (`failed`), or timeout text
   ("find it there at sidecar.local"). Disabled during the join; all pollers pause.
9. **T1.9 Forget network** → `POST /wifi/forget` (no confirm); disabled when no stored ssid; message "Forgotten[:
   Ethernet from the next start.]".
- Note: one network at a time; join restarts Sidecar on Wi-Fi; fallback after `trialSecs` (shown in the note, default
  90) to the previous setting (Ethernet if Wi-Fi was off); key stored only as the network key; page has no login.

### Access (pairing)
10. **T1.10 Pairing code state** (display): gate on → "on — N device(s) remembered"; fixed → "a fixed code from
    cmdline.txt (a development card) — N device(s) remembered" (red); off → "off on this card (cmdline.txt paircode=0):
    anyone on this network can change Sidecar" (red). From `/pair/status {gate, clients}`.
11. **T1.11 This device** (display): "no code needed" / "paired and remembered" / "paired for this visit only" /
    "not paired".
12. **T1.12 Forget this device** → confirm "Forget this device? This browser will ask for the pairing code again." →
    `POST /pair/forget`; clears stored secret.
13. **T1.13 Forget every device** → confirm "Forget every paired device? Every browser and sdboot.py will need the
    pairing code again." → `POST /pair/revoke`. Both disabled when gate off or not paired. Note: revoking also turns
    the MIDI bridge off.

### Rytm MIDI bridge (data: `status.midibridge` every 1 s; token from `GET /midibridge`)
14. **T1.14 Bridge** (display): `connected [from <client>] | on, waiting for a client | off — port <port>` +
    " — OS UPGRADES ALLOWED" / " — +DRIVE WRITES ALLOWED" (red when either).
15. **T1.15 Traffic** (display): `to the <box> <toRytm> (<toRytmMsgs> msgs), from it <fromRytm>; <drops> dropped (the
    tool did not read), <blocked> OS upgrade and <blockedData> +Drive write message(s) blocked[, <tooLong> too long,
    <junk> stray bytes][, <rytmFail> USB send(s) failed]` (bytes as B, or KB from 10 KB).
16. **T1.16 Token** row (visible only while on and a token is known): `<code>` token + **Copy** button (clipboard;
    "token copied"). Token fetched via `GET /midibridge {token, client}` when on and unknown or when the client changes.
17. **T1.17 Turn on for this boot** → `POST /midibridge/set {on:1}` (answer may carry a new token); disabled when on.
18. **T1.18 Turn off** → `{on:0}`; disabled when off.
19. **T1.19 allow OS upgrades through the bridge (this session only)** checkbox → confirm on enabling ("A tool connected
    to it could then flash the box. This lasts until the bridge is turned off.") → `{os:1|0}`; reflects
    `midibridge.osUpgrade`; disabled while the bridge is off.
20. **T1.20 allow +Drive writes: put, delete, clear, move (this session only)** checkbox → confirm on enabling ("could
    then replace, delete or clear projects and samples") → `{data:1|0}`; reflects `dataWrites`; disabled while off.
- Note text: TCP 7330, off at every start, challenge with the token (new at every turn-on); computer command line
  `SIDECAR_BRIDGE_TOKEN=<token> python3 tools/rytm_bridge.py --pi <status.host>.local`, tool at `tcp:127.0.0.1:7321`.
  Unused by the page: `connects, replaced, refused, lockedAddrs, dropBytes, flushed, queued, rateBps`.

### SD card speed (data: `status.sdtest`)
21. **T1.21 Verdict** (display): running → `testing: <phase>, <progress> %`; done → `verdict` text coloured by
    `level` (2 ok, 1 warn, 0 err); never → "not tested yet".
22. **T1.22 Measured** (display): `write <writeMBps> MB/s, read <readMBps> MB/s, 32 KB reads <rand32Iops>/s (99 % within
    <rand32P99Ms> ms, worst <rand32MaxMs> ms; <mixedMaxMs> ms while writing), read-ahead <aheadMs> ms`.
    Not shown: `voices`, `voicesRec`, `streams` (the "notes that stream at once" result), nor `status.stream.vols`.
23. **T1.23 Run test** → confirm "Run the SD card test now? About a minute; the sound may drop out meanwhile." →
    `cmd sdtest=start!`; hidden while running.
24. **T1.24 Cancel** → `cmd sdtest=cancel`; visible while running. **T1.24b progress bar** (`progress`, while running).
    Message line shows `phase` on failed/cancelled.
- Note: temp file in `/.rytm` up to 256 MB; result sets streaming read-ahead and the number of streaming notes.

### Storage (data: `status.stor`, `status.library`)
25. **T1.25 Volumes** (display, kv): SD and USB always, USB2/USB3 when not absent, NVME unless unavailable. Text per
    state: mounted `<fs> · <free> free of <total> · <link> · <model> · pulled without eject N×` (or "free space not
    counted (stor=free:<vol>)"); present "not mounted: <why>"; ejected "ejected: safe to remove"; unavailable "not on
    this board"; absent "none (<why>)". Plus `exFAT: on/off in this build`.
26. **T1.26 Library** (display): from `status.library`: OFF "off (no card)", FAILED, LOADING, WALKING `<files> files,
    looking at the card`, else `<files> files (<bytes>), <pct> % hashed, <pending> pending | all hashed` +
    `, <dups> duplicates (<dupBytes>)`, `, <missing> missing`, `, <unreadable> unreadable`, `, <recordings> recordings
    indexed`, " · its index is a newer Sidecar's: read-only here", " · waiting: <waiting>".
27. **T1.27 Bench volume** select: the mounted volumes' names (SD, USB, USB2, USB3, NVME).
28. **T1.28 Run bench** → confirm (256 MB temp file; SD: "a few minutes, and the sound may drop out", else "a minute or
    so") → `cmd stor=bench:<VOL>`; hidden while running.
29. **T1.29 Cancel** → `cmd stor=cancel` (while `stor.bench.state=running`), with progress bar and message
    `<vol>: <phase>, <progress> %`.
30. **T1.30 Eject** → `cmd stor=eject:<VOL>` (no confirm); visible only for a mounted non-SD volume, not while benching.
31. **T1.31 Bench result** (display, `<pre>`): `stor.bench.table` when `bench.have`.
- Note: refused while the Rytm plays or records; same as console `stor=bench:USB`.

---

## T2. Sound

### Sound
1. **T2.1 MIDI notes** seg On/Off → `cmd notes=1|0`; reflects `status.notes`.
2. **T2.2 Output** seg Main/Tracks → `cmd out=main|tracks`; reflects `status.out`.
3. **T2.3 IN L/R source** seg (needs feat fxin) Inputs/FX return → `cmd fxin=0|1`; reflects `status.fxin.state`
   ("on"=FX return, "off"=Inputs). Side note: "FX return on IN L/R (channels 10/11)", "asked, the Rytm still shows
   inputs", "not supported by this Rytm build", "waiting for the Rytm" (from `fxin.want/state`). When on, a feedback
   warning is shown (never route ch 10/11 back into the Rytm) and the Record tab renames channels 11/12 to
   "FX RETURN L/R".
4. **T2.4 Computer audio** seg On/Off → `cmd mac=on|off`; reflects `status.mac`; disabled with title "not in this
   gadget mode" when `mac === null`.
5. **T2.5 USB-C mode** seg Class compliant/Overbridge → `cmd usbmode=class|overbridge`; switching to Overbridge asks a
   confirm (vendor requests and the async channel reach the Rytm unfiltered, OS updates can reach it; replugs now).
   Reflects `status.usbMode.set`; a button is disabled when its mode is not in `usbMode.modes` (title "not in this
   build (no circle-gadget-mirror.patch)" or "USB-C is not the Sidecar's device here (cmdline.txt gadget=)").
   Side text from `usbMode`: "now: the Rytm itself" / "now: replugging" / "now: the Sidecar device [(no box read
   yet)]", "; not in this build: class compliant runs" when set≠runs, " (cmdline.txt usb=)" when from=cmdline.
   Overbridge warning note shown while set (or being set) to overbridge.
6. **T2.6 Machine** row: voice select (options in order BD, SD, RS/CP, BT, LT, MT/HT, CH/OH, CY/CB; values = voice
   index 0,2,7,1,3,5,4,6), machine select with exactly **plaits, juno, daisy, dsps, dd, fm**, **Set** →
   `cmd notemach=<v>:<name>`; confirmed when `status.machines[v].toLowerCase()` matches. "now: <machine>" text.
   Changing the voice loads its current machine into the select (a machine not in the list, e.g. live `WAVE`, leaves
   the select blank).
7. **T2.7 Drone**: voice select (`all` + the 8 voices as above) + seg On/Off → `cmd drone=<all|v>` / `cmd drone=off`;
   reflects `status.drone` (-1 off, 8 all, 0..7 a voice; the select follows it).
8. **T2.8 FIFO target**: number field min 24 step 8 (default 96; follows `status.fifoTarget`), **Set** →
   `cmd fifo=<n>`; "now: N frames"; when the device clamps, the feedback reads "set to N (the limit)".

### Poly tracks (data: `status.poly[]`, `status.inst`)
9. **T2.9 Poly row** per seq track (only when `status.poly` has entries; else "No seq track."): label `T<t>`,
   - VOICES select AUTO(0),1..8;
   - ALLOCATION select REASSIGN(0)/ROTATE(1)/RESET(2);
   - UNISON select OFF(1),2..8;
   - DETUNE number 0..127; SPREAD number 0..127;
   - **Set** → `cmd seq=poly:<t>:voices=<0-8>,alloc=<reassign|rotate|reset>,unison=<1-8>,detune=<0-127>,spread=<0-127>`.
   - (display) `p.info` + " (the track's default)" when `!p.own`.
   Rows are not rebuilt while a field inside has focus.
10. **T2.10 Instances** (display): `Instances <used> of <inst.total>, <bytes/1024> KB each[, <noroom> notes found no
    free instance]` (used = sum of `inst.v[].on` where `path=="inst"`). This is the only "budget" display.

### Sequencer (seqtop; data: `status.seqx {key, scale, qnt, seed, fixed, t:[...]}`)
11. **T2.11 Pattern row** (shown once `seqx` exists; else "No pattern yet."): KEY select C C# D D# E F F# G G# A A# B;
    SCALE select CHR MAJ MIN DOR PENT PHR LYD MIX LOC HMIN MMIN PMAJ BLUES WHOLE; QNT select OFF/EDIT/PLAY; SEED
    number 0..9999; **FREE** checkbox (checked when `!seqx.fixed`); **Set** → two lines
    `cmd seq=key:<KEY>:<SCALE>:<off|edit|play>` and `cmd seq=seed:free` or `cmd seq=seed:<n>`.
12. **T2.12 Track row** per `seqx.t[]` (else "No seq track."): label `T<t>`;
    SPEED select follow 1/8 1/4 1/2 3/4 3/2 2 2/3 5/4 7/8; DIRECTION fwd rev pend ping rnd brown;
    RANDOM NOTES mode off/steps/track, low note 0..127, octaves 1..4, weight flat/root/chord/low/high/step;
    SEED MOD source P 0..16, range 2..64, SEED QUANT step/loop/bar, SEED AFFECTS notes/chance/order/all;
    **Set** → four lines: `seq=spd:<t>:<spd>`, `seq=dir:<t>:<dir>`,
    `seq=rnd:<t>:mode=<m>,low=<n>,oct=<n>,wght=<w>`, `seq=smod:<t>:src=<n>,range=<n>,quant=<q>,aff=<a>`.
    (display) "seed +<off>" when a SEED MOD source is set. Fields from `t.spd, t.dir, t.rnd[4], t.smod[4], t.off`.
13. **T2.13 Step editor** (always present; track list from `seqx.t`):
    - Track select `T<t>`; Step number 1..128 (default 1) — changing either reloads the editor from `seqx.t[].x[]`;
    - Ratchet/arp mode select OFF(-1), chord, walk, up, down, updn, rnd, played, conv;
    - count 0..16 (default 0); rate auto 2 1 2/3 1/2 1/3 1/4 1/6 1/8; velocity curve flat up down updn;
      pitch per repeat -24..24; arp octaves 1..4; gate % 1..100 (default 100);
    - FX 1 command + value text, FX 2 command + value text; commands --- RTG DLY CUT CHN RND RNV OCT TRS JMP JRN LOP
      SKP DIR FIL (value shown: DIR by name fwd..brown, LOP as `<n>x<m>`, others numeric);
    - **random notes** checkbox; **lock P** number 1..32; **cond** text; **slide** checkbox;
    - **Set** → `seq=rtrg:<t>:<s>:off` or `seq=rtrg:<t>:<s>:cnt=<0-16>,rate=<r>,vcrv=<c>,pcrv=<-24..24>,mode=<m>,oct=<1-4>,gate=<1-100>`;
      `seq=fx:<t>:<s>:1:<off|CMD:value>`, same for column 2; `seq=rndstep:<t>:<s>:0|1`; when lock P ≥ 1 and changed
      since load: `seq=lcond:<t>:<s>:<P>:<cond|--->` and/or `seq=slide:<t>:<s>:<P>:0|1`.
    - Cond text as loaded: `--- fill !fill pre !pre nei !nei 1st !1st`, ratios `A:B` (codes 9..43), `N%` (44+).
      Load format: `x[] = {s, rt:[cnt,rate,vcrv,pcrv,mode,oct,gate], fx:[[cmd,val],[cmd,val]], r, lc:[[P,code]], sl:[P]}`;
      the mode shows OFF unless `rt[0]>=2 || rt[4]>=2`.
    ```js
    // seqxStepLines: the lock condition and slide go only when changed
    if ((f.lp|0) >= 1 && !(same && String(was.lc) === String(f.lc ?? "").trim())) l.push("seq=lcond:"+ts+lp+":"+(lc||"---"));
    ```

### Display
14. **T2.14 Screensaver** seg Off/15 min/1 h/4 h → `cmd screensaver=0|15|60|240`; reflects `status.screensaver`.
    Side text: "no display attached" (`display:false`) or "the screen is black now (a touch wakes it)" (`blank`).
15. **T2.15 Brightness** slider 5..100 step 5 (default 100), live "N %" label; on release → `cmd brightness=<n>`;
    follows `status.brightness` when not focused. Note: dims the picture, not the backlight; kept in
    `/.rytm/display.txt`; cmdline.txt overrides at boot.

---

## T3. Send FX (tab needs feat sendfx = 16)

### Send FX (read-only)
- **T3.D1** Per FX (2, from `status.fx[]`, redrawn only while this tab is open): `FX n · <type>` and
  `returns PRE on 2/3 | POST on 0/1` (`post`), 12 vertical send bars (height = `send[k]/127`, tooltip the value),
  labelled 1..12. No type or parameter controls: the kit on the Rytm sets them.
1. **T3.1 Kill tails** → `cmd killfx`.
2. **T3.2 Stats to the log** → `cmd sendfx`.
- Reference only (not in the page; docs/send-effects.md): types CHORUS, COMB, CRUSH, RINGMOD, HALO, SPACE, RINGS,
  CLOUDSEED, STUTTER. P1 = ROUTE on every type (0..63 PRE, 64..127 POST); P2..P5: CHORUS RATE/DPTH/DLY/FDBK; COMB
  TUNE/DCY/DAMP/SPRD; CRUSH RATE/BITS/DRV/TONE; RINGMOD FREQ/SPRD/SHPE/LFO; HALO DCY/MOD/TONE/SHIM; SPACE
  TIME/RPT/MODE/AGE; RINGS PTCH/MODL/BRIT/DCY; CLOUDSEED CHAR/DCY/DAMP/MOD; STUTTER ENG/LEN/D/P/GATE.

### Master FX (data: `status.ins.mfx {byp, src, rep, onmain, lev, trim, gr, on, s[4]:{t,p[4],l[4],v[4],mix,pair,send}, peq[4]}`)
Section is rebuilt from `/status` only when it changed and no control inside has focus.
3. **T3.3 On / Bypassed** toggle button: label "On" (lit) when `byp=0` → `cmd mfx=byp:1`; "Bypassed" → `cmd mfx=byp:0`.
4. **T3.4 SRC** toggle: label `SRC RET` / `SRC MIX` (lit in MIX) → `cmd mfx=src:mix` / `cmd mfx=src:ret`.
5. **T3.5 LEV** slider 0..127 (100 unity) → on change `cmd mfx=lev:<v>`; value printed after.
6. **T3.6 STEM TRIM** slider -24..0 dB → `cmd mfx=trim:<v>`; "N dB".
7. **T3.7–T3.10 Slot 1..4 TYPE** select: OFF FILTER CRUSH DRIVE EQ COMP DELAY TREMOLO RINGMOD AMP SAT CHORUS COMB
   SPACE RINGS CLOUD HALO → `cmd mfx=<n>:type:<TYPE>`.
11. **T3.11 Slot P1..P4** sliders (per non-OFF slot, 4 each = up to 16): 0..127, label = `s.l[k]` from the device,
    value text = `s.v[k]` (device-formatted) → `cmd mfx=<n>:p<k>:<v>`. The page holds no per-type label table.
12. **T3.12 Slot MIX** slider 0..127 (only when `s.send` — a send-type effect in the slot) → `cmd mfx=<n>:mix:<v>`.
13. **T3.13 AMP mode** toggle (only when type AMP): "L/R pair" (lit, `pair=1`) / "One on L+R" →
    `cmd mfx=<n>:pair:<0|1>` (sends the opposite).
14. **T3.14 Stats to the log** → `cmd mfx=stats`.
15. **T3.15 Clear the chain** → `cmd mfx=reset` (no confirmation).
- **T3.D2 Limiter** (display): `Limiter: <gr> dB of reduction` (every second).
- **T3.D3 Mode note** (display): SRC RET text (the chain takes what the Sidecar sends back; the Rytm's own mix is not
  in it: the Pi can add to that mix, not replace it); SRC MIX text (8 stems through the chain, panned; tracks on ROUTE
  TO MAIN stay analog; delay/reverb stay outside) or, when `rep=0`, the older-mod text (no pans/routing: summed mono,
  take every track off ROUTE TO MAIN or hear them twice); plus ` <onmain> voices are still on main.` in MIX.
- Reference (docs/insert-fx.md, not in the page): FILTER CUT/RES/MODE/DRV; CRUSH RATE/BITS/DRV/MIX; DRIVE
  DRV/SHPE/TONE/MIX; EQ LOW/MID/HIGH/FREQ; COMP THR/RAT/SPD/GAIN; DELAY TIME/FDBK/MOD/MIX; TREMOLO RATE/DPTH/SHPE/PAN;
  RINGMOD FREQ/SHPE/MOD/MIX; AMP MODL/GAIN/TONE/LEV; SAT CHAR/DRV/TONE/MIX; send types as in T3 reference + MIX.
- **Not exposed by the page** though the console has them: POST EQ (`mfx=eq:hpf|lpf|low|high:V`, `mfx=eq:off`;
  `mfx.peq` is in /status), `mfx=<n>:off`.

---

## T4. LFO (data: `status.lfo {n, kit, l:[{tgt,par,pn,np,wav,rate,rn,sync,trig,dep,base,des,ph}]}`)

Built as `n` cards (8 live). All buttons disabled while offline. Wave/sync/trig use the pending model (feedback "…"
next to the card title). Note: saved per kit, switched with the Rytm's kit; also on the Rytm's LFO page (TRK + YES);
the target's value returns when the LFO stops.

Per LFO `i` (1..8), so each item exists 8 times:
1. **T4.1 Target** select: OFF, V1..V8 (the voices BD BT SD LT CH/OH MT/HT CY/CB RS/CP), FX1, FX2, I1..I8 (voice INSERT
   chains), B1..B3 (FX bus inserts), O1..O8 (voice OUT routes) — 30 options → `cmd lfo=<i>:off` for OFF, else
   `cmd lfo=<i>:tgt:<lowercase target>`. Reflects `tgt`.
2. **T4.2 Parameter** select (disabled for OFF): V1..V8 → P1..P16; FX1/FX2 → P2..P5; I*/B* → A P1..A P4, B P1..B P4,
   EQ HPF, EQ LPF, EQ LOW, EQ HIGH; O* → LEV, PAN, WID. The current one gets the device's name appended (`pn`).
   Value = index → `cmd lfo=<i>:par:<k>`.
3. **T4.3 Wave** seg SINE TRI SAW+ SAW- SQR S&H RND DESIGN (values 0..7) → `cmd lfo=<i>:wav:<0-7>`.
4. **T4.4 Rate mode** seg Free/Clock (0/1) → `cmd lfo=<i>:sync:<0|1>`.
5. **T4.5 Rate** slider: Free 0..127, label Hz = `0.02 × 1000^(rate/127)` (0.02–20 Hz, 2 decimals below 10 Hz);
   Clock 0..18 → 1/32 1/16T 1/16 1/8T 1/16D 1/8 1/4T 1/8D 1/4 1/2T 1/4D 1/2 1BART 1/2D 1BAR 1BARD 2BAR 4BAR 8BAR →
   on change `cmd lfo=<i>:rate:<v>`. (Device's own text `rn` is not used.)
6. **T4.6 Retrig** seg Free/Trig/Play (0/1/2) → `cmd lfo=<i>:trig:<0-2>`.
7. **T4.7 Depth** slider -64..63, label signed (`+N`) → `cmd lfo=<i>:dep:<v>`.
8. **T4.8 Design canvas** 320×96, pointer/touch drawable: 16 steps, value -64..63 by y, step shape set by the brush;
   grid of 16 columns + centre line, curve drawn (HOLD flat, RAMP linear to next, SMTH smoothstep); playhead line at
   `ph/1000` when wave = DESIGN. On release → `cmd lfo=<i>:des:<48 hex>` and, if wave ≠ DESIGN, `cmd lfo=<i>:wav:7`.
   ```js
   // per step: (value+64) as 2 hex digits, then shape 0..2 as 1 hex digit; 16 steps = 48 chars
   designEncode = steps => steps.map(x => (clamp(x.v,-64,63)+64).toString(16).padStart(2,"0") + (x.s%3).toString(16)).join("")
   ```
9. **T4.9 Brush** seg HOLD/RAMP/SMTH (0..2): page-local only (no command; default HOLD; not persisted).
10. **T4.10 Design presets** buttons ramp, tri, steps, rnd → `cmd lfo=<i>:pre:<name>` (and expects wave → DESIGN).
- Unused fields: `np`, `base`, `rn`, `lfo.kit`.

---

## T5. Record

### Record (data: `status.rec`)
1. **T5.1 Record / Arm / Disarm / Stop** button: idle → "● Record" (Manual) or "● Arm" (Arm mode); armed → "■ Disarm";
   recording/closing → "■ Stop". Idle click: requires ≥1 channel ("select a channel first"); if the selection needs
   > `70 %` of the destination's write speed asks a confirm (needed MB/s, % of the card's/drive's MB/s, measured vs
   estimated, blocks missed become silence, "Record anyway?"); then pushes settings (`rec=ch:`, `rec=bits:`,
   `rec=name:`) and sends `cmd rec=start` or `cmd rec=arm`. Busy click → `cmd rec=stop`.
2. **T5.D1 Elapsed** (display) `h:mm:ss` from `rec.frames/48000` (0 while armed); state text: "recording is off
   (cmdline recbuf=0, or no card)" (`ready=0`), "armed: waiting for PLAY (last: <take>)", the take name, "<take>:
   closing the files", "last take: <take>".
3. **T5.D2 Free/remaining** (display): `<free> free[ on <vol>] · h:mm:ss left at this selection` (from `freeMB` and
   the selection's byte rate), or "<vol> not mounted" (`volOk=0`), or "free space on <vol> not counted
   (stor=free:<vol>)" (`freeKnown=0`).
4. **T5.D3 Warnings** (display, red): "<drive> not mounted: plug it in, or record to the SD card"; "<the card|the
   drive> fell behind: <drops> blocks dropped (<silence/48> ms written as silence)"; "<outShort> Sidecar frames
   missing"; `rec.error`; `abandoned` text.
5. **T5.2 Start and stop** seg Manual / "Arm: PLAY starts, STOP ends": page-local (stored in
   `localStorage["sidecar.rec"]`), decides start vs arm; disabled while busy; set to arm from `rec.arm` while busy.
6. **T5.3 Bit depth** seg 24-bit/16-bit → `cmd rec=bits:<24|16>` (pending, confirmed by `rec.bits`); idle only.
7. **T5.4 Record to** seg: SD card + each mounted drive (USB drive, USB drive 2, USB drive 3, NVMe SSD) + the current
   destination even when unmounted ("(not mounted)") → `cmd rec=vol:<SD|USB|USB2|USB3|NVME>` (only on click; pending
   confirmed by `rec.vol`); idle only. A non-SD choice shows the drive note (FAT32/MBR, blue USB 3 port, run the bench,
   eject before pulling).
8. **T5.5 Take name** text, maxlength 24, placeholder "the project's name"; on change validated `^[A-Za-z0-9_-]{0,24}$`
   (else "take name: up to 24 of A-Z a-z 0-9 _ - (empty: the project's name)") → `cmd rec=name:<n>`; disabled while
   busy; reflects `rec.prefix` while busy. Hint: `<name|<project>>_2026-10-27_1432 (_2, _3 ... in the same minute) in
   /Recordings | <VOL>:/Recordings`.
9. **T5.D4 Card/drive stats** (display): `<Card|<vol> drive>: <cardKBps> MB/s while writing (needs <needKBps>), worst
   write <worstWriteMs> ms, buffer <ringMs> s (most used <ringMax/ringSlots> %), <bytes> written.` or `Buffer: <ringMs> s
   at the device's selection.`
- On first idle `/status` the page pushes its remembered channels/bits/name if they differ from the device's.

### Channels
10. **T5.6 Select all** (all non-hidden channels) / **T5.7 None** → `cmd rec=ch:<ids comma list|none>`; idle only.
11. **T5.8 Channel checkboxes** (25), each with a peak meter (`rec.peak[id]` 0..1000 → width/10 %, "hot" ≥ 990; shown
    only for selected channels while armed/recording) → `cmd rec=ch:<list>`; idle only. Groups and ids:
    - Master: 0 MASTER (stereo)
    - Drum machine inputs: 1 MAIN L, 2 MAIN R, 3 BD, 4 SD, 5 RS/CP, 6 BT, 7 LT, 8 MT/HT, 9 CH/OH, 10 CY/CB,
      11 AUDIO IN L, 12 AUDIO IN R (11/12 read "FX RETURN L/R" when fxin is on)
    - Sidecar voices: 13 BD, 15 SD, 20 RS/CP, 14 BT, 16 LT, 18 MT/HT, 17 CH/OH, 19 CY/CB (id = 13 + voice index)
    - Send FX returns: 21 FX1 (stereo), 22 FX2 (stereo)
    - OUT route pairs: 23 PRE (stereo), 24 POST (stereo)
    - A4 box (id 3): ids 3–6 and 13–16 renamed T1..T4; 7–10 and 17–20 hidden and deselected.
12. **T5.D5 Selection summary** (display): `<n> files · <MB/s> · <load> % of <the card|vol>'s <speed> MB/s[ (estimated)]`
    (red above 70 %); stereo ids (0, 21–24) count as 2 samples. Speed from `rec.speedKBps/speedMeasured`.

### Takes (listing via `GET /fs/ls` of `/Recordings` and `/<VOL>/Recordings` for each mounted drive; newest 50 folders per volume)
13. **T5.9 Refresh** → re-list. Auto re-list when a take ends or a drive comes/goes (while on this tab).
14. **T5.10 Sort** by Take (name, natural order) or Date: header buttons toggle direction (▾/▴); kept in
    `localStorage["sidecar.recsort"]`, default newest first.
15. **T5.11 Takes table** rows: Take (+ " · <vol>" for drives), Date, Files, Size, Channels.
16. **T5.12 Channel play buttons** (one per file named `NN_<name>.wav`, label "▶ <name>") → `cmd play=start:<take
    id>/<NN>` (take id `take_004` or `USB:take_004`); pending 2 s until `status.play` confirms (aria-pressed on the
    playing one). Refused locally while recording ("a take is recording: no playback now").
17. **T5.13 Stop** (playback) → `cmd play=stop`; enabled while `play.state` is 2 or 3.
18. **T5.D6 Playback state** (display): `Playing <take> · <ch> · <pos> / <len> · level <level>[ · error]`.
19. **T5.14 Download** (per take) → every WAV via `GET /fs/get` in 64 KB pieces into progress rows (Cancel), each saved
    as a file. Refused for the take being recorded.
20. **T5.15 Delete** (per take) → confirm "Delete the take <id> (<n> files, <size>)[ from the <drive>]?" →
    `POST /fs/del` each file, then the folder. Refused for the take being recorded.
- Note: one WAV per channel (mono; Master and FX returns stereo), same start frame and length.

### Sample (data: `status.samp`)
21. **T5.16 Source** select: `in` AUDIO IN L/R, `main` MAIN (resample), `track:1..8` BD SD RS/CP BT LT MT/HT CH/OH
    CY/CB, `voice:1..8` Sidecar voice BD BT SD LT CH/OH MT/HT CY/CB RS/CP.
22. **T5.17 Start** select: now, thr (threshold), play (the Rytm's PLAY), bar (its next bar).
23. **T5.18 Threshold dB** number -90..0, default -30 (sent as absolute value).
24. **T5.19 Length (bars, 0 free)** number 0..64, default 0.
25. **T5.20 Slices** select: trans (transients), grid:16, grid:8, off (none).
26. **T5.21 ● Arm / record** → five lines: `samp=src:<src>`, `samp=start:<now|play|bar|thr:<abs dB>>`,
    `samp=len:<n>`, `samp=slices:<x>`, `samp=arm`.
27. **T5.22 ■ Stop** → `cmd samp=stop`.
28. **T5.D7 Sampler state** (display): idle/armed/recording (+ `ms` s)/captured/writing/done/failed + ` · <bpm> bpm`,
    ` · last <wav> (<nSlices> slices)`, ` · <error>`.
- The fields are not loaded back from `status.samp` (src, thr, bars, slices exist there but the page ignores them).
- Note: one take into `/Samples/<project>/` (24-bit), trimmed and normalised (free takes), sliced; MULTISAMPLE lists it
  at once (`/MULTISAMPLE/<project>/`, slices on keys from C1); DSP SAMPLE after the next boot.

### Auto-sampler (data: `status.asamp`)
29. **T5.23 Source** text, default `fm:0`; formats (tooltip): `fm:PAT`, `juno:PAT`, `voice:V`, `track:T[:CH[:chro]]`
    (Rytm track 1..12), `ext[:usb|dev|rytm][:CH][:lr|l|r]` (external synth via MIDI out + AUDIO IN).
30. **T5.24 Notes** text, default `c2:c6:3` (from:to:interval semitones).
31. **T5.25 Velocities** text, default `100`.
32. **T5.26 Hold ms** number, default 1500. **T5.27 Release ms** number, default 2500. **T5.28 Name** text, placeholder auto.
33. **T5.29 Start** → seven lines: `asamp=src:<s>`, `asamp=notes:<n>`, `asamp=vel:<v>`, `asamp=hold:<ms>`,
    `asamp=tail:<ms>`, `asamp=name:<name|auto>`, `asamp=start`.
34. **T5.30 Cancel** → `cmd asamp=cancel`.
35. **T5.D8 Progress** bar `done/total` and state text: idle/taking/writing (+ `label`)/done/failed/cancelled +
    ` · <sfz> (<written> samples, <loops> loops)` + ` · <error>`. (`name`, `latMs` unused.)

---

## T6. User machines (data: `GET /um` every 2 s while on this tab; JSON array of `{t:"plugins"|"plugin"|"slot"|"mem"}`)

- **T6.D0** Note shown only when feat userslots is **missing**: machines can be kept but tracks cannot play them.
1. **T6.D1 Project** (display) `plugins.project`; info `<n> package(s) in <dir|/Plugins>[ · scanning]`.
2. **T6.1 Rescan** → `cmd um=rescan` (then re-polls at 0.4 s and 2 s).
3. **T6.2 Upload machine (.rmp)** → file picker (accept .rmp, multiple) → chunked upload into `/Plugins` (see T10.U),
   progress rows, then rescan; message "uploaded /Plugins/x.rmp: done, …".
4. **T6.3–T6.7 Slot U1..U5** cards: header `U<n> · <state>[ · <ver>][ · <x> %/voice]` (state EMPTY/READY/MISSING/BAD/
   NO_ROOM…, red for MISSING/BAD/NO_ROOM), name ("(empty)" or "!<name>" when missing), **assign select**:
   "(empty)" + every fitting installed package `<name> <ver>` (+ the current unfit/missing one as "!<name>") →
   `cmd um=assign:<n>:<id>` or `cmd um=clear:<n>`; source line: saved with the project / from the project's sounds /
   inherited from the previous project / from an imported slot list / empty (cleared) / updated from the project's
   sounds; errors: "fingerprint <fp> matches several machines: pick one" (collision), "needs a machine with fingerprint
   <fp> (<name>)" (unknown), "missing: install <name> <ver>"; extras " · its sounds use fingerprint …",
   " · its sounds use more than one machine".
5. **T6.D2 How slots resolve** (display) from `plugins.prints`: rytm / waiting / older firmware texts.
6. **T6.8 Start this project empty** → confirm "Start this project with U1..U5 empty? Nothing is inherited or filled
   from the project's sounds." → `cmd um=empty`.
7. **T6.9 Export slot list** → downloads `<project>.slots.json`:
   `{"format":"sidecar-slots","version":1,"project","slots":[{slot,id,ver,name,fp}|{slot,empty:true}]}`.
8. **T6.10 Import slot list** → file picker (.json/.txt). Accepts that JSON or plain lines `U<1-5> <id> <a.b.c>`;
   confirm when the list's project differs ("This slot list is for project X. Apply it to Y?"); sends per slot
   `cmd um=put:<n>:<id>:<ver>[:<name≤10>]` or `cmd um=put:<n>:-:0.0.0`; message "imported N slots - not installed:
   …" / "- every machine is installed".
9. **T6.11 Packages table** (display + action) per `plugin`: Name, ID, Ver, File (size), FP, Code+data
   (`image+bss`), State/voice (`state`), CPU/voice (measured `100·ns/block_ns` % + `ns/1000` µs/block when
   `blocks&&ns`, plus declared `~cpu/10 % decl.`), Slots (`U1 U3`), Fits (badge fits / no + `why` + `target`).
   Empty: "no machines in /Plugins: upload a .rmp".
10. **T6.12 Delete** (per package) → confirm "Delete <file>?" → `POST /fs/del?path=<file>`, then rescan.
11. **T6.D3 Memory bars** (display) per `mem` item: Code, Data, Voice state, SD card — `used / size`, red > 95 % or over.
12. **T6.D4 Fit summary** (display): `Code a/b · Data … · state limit X per voice — everything fits` or `— does not fit:
    <over>, U<n> <bad state>`.
- No per-machine parameter or preset controls here (presets are in T8.3). Note: CPU measured once played, % of one Pi
  render core and µs per 12-frame block; before that the package's declared figure (% of a Teensy voice budget).

---

## T7. Pool (tab needs feat pools = 256; data: `GET /pool?l=<smp|wt|inst>&b=<0-7>` every 2 s, or `/presets` for JUNO/FM)

1. **T7.1 List** seg SAMPLES / WAVETABLES / INSTRUMENTS / JUNO / 6-OP FM (kept in `localStorage["sidecar.pool"]`). For
   smp/wt/inst a switch sends `cmd pool=<k>:shown:<A-H>` (the bank a view shows: the sampler's takes go there).
   JUNO/FM swap the bank view for the preset view (T7.15+).
2. **T7.D1 Project** (display) `st.project`.
3. **T7.2 Bank** seg A..H (kept in `localStorage["sidecar.poolbank"]`) → `cmd pool=<k>:shown:<B>` and refetch.
4. **T7.D2 RAM** (display) `<used+tables> of <budget> (<pct> %)` + bar (red ≥ 95 %).
5. **T7.D3 Lock banner** (display): "<LIST> is locked: <why> (nothing is changed or written)" or "is read-only here:
   <why> (edits are not written to the card)". Locked disables every edit.
6. **T7.3 Select unused** → `GET /pool?l=<k>&b=<b>&u=1`; selects the returned `unused` rows (any bank) and shows a
   warning `<n> rows of <LIST> selected (banks …): <j.warn>` (the limitation: a p-lock that has not played yet is not
   known). Message when none: "every row of <LIST> was seen playing in this project".
7. **T7.4 Select none**.
8. **T7.5 Unload selected (N)** → confirm `UNLOAD N ROWS OF <LIST>?` + one line per in-use row + the warning + "(Undo
   takes back only the last one.)" → batched `cmd pool=<k>:unload:<ROW>[:yes],<ROW>…` (≤190 chars a line; `:yes` on
   rows in use); answers read from the log; result "<done> of <n> unloaded[; refused: …]" ("rows in use are not
   unloaded while the Rytm plays").
9. **T7.6 Undo** → `cmd pool=<k>:undo`; result from the log ("undone").
10. **T7.D4 Count** (display) `<n> rows in <LIST>` / loading. **T7.7 Refresh**.
11. **T7.8 Rows table** (bank's rows; first row `<B>000 OFF` fixed): checkbox (select), Row (`A001`), Name (tooltip
    path; MISSING also shows the path), State badge EXACT/MOVED (ok) MISSING (err) CHANGED (warn) PENDING/UNVERIFIED/
    INPUT/BUILT-IN (muted), Size (+ ` · <members> samples` for instruments, ` · ST`/` · M` channels, ` · RAM` always
    in RAM), Played (`used`), Now (`users`). Row format `[row,type,name,state,path,used,users,size,members,ch,ram]`.
    Empty bank: "bank B is empty: add files from the Files tab (+SMP / +WT / +INST, Fill bank)".
12. **T7.9 Accept** (only CHANGED) → `cmd pool=<k>:accept:<ROW>`.
13. **T7.10 Replace** (sample/instrument rows) → opens the picker (T7.12) in the row's folder (or /Samples,
    /WAVETABLES, /MULTISAMPLE) → `cmd pool=<k>:replace:<ROW>:<path>[:yes]`.
14. **T7.11 Unload** (row) → `cmd pool=<k>:unload:<ROW>[:yes]`.
    - P3 rule for T7.10/T7.11: a row with `users>0` or `used>0` asks first ("ROW A001 USED BY N SOUNDS - REPLACE?" /
      "ROW A001 PLAYED IN THIS PROJECT (Nx) - UNLOAD?") and is sent with `:yes`; if the device answers "IN USE:
      REPLACE?" the page asks then. "PLAYING: STOP FIRST" → "not changed while the Rytm plays". Paths > 159 chars refused.
      Device results: IN USE: REPLACE?, PLAYING: STOP FIRST, NOT FOR THIS POOL, POOL LOCKED, NO SUCH FILE, NO SUCH ROW,
      000 IS OFF, BUILT-IN, BANK FULL, IN POOL, READING, BUSY, EMPTY, SET (parsed from `pool: <k> <ROW> …: <RES>` log lines).
15. **T7.12 Replace picker**: title "Replace <LIST> <ROW> (<name>) with:", current folder, **Up**, **Cancel**, list of
    folders (open) and matching files (WAV/AIFF, or .sfz/.elmulti for INSTRUMENTS) with size; a file click applies.
- **T7.D5 Message line** and the long note (3 lists × 8 banks × 128 rows, row 000 OFF; MISSING/CHANGED meanings; JUNO
  and 6-OP FM are the preset lists the Rytm's knob A shows).

JUNO / 6-OP FM view (`GET /presets?k=<juno|fm>&f=-1&o=0&n=200` for the list; `f=<folder>&o=<off>&n=50` for the index):
16. **T7.13 List** (display + action): PAT, preset name ("-" empty; "built-in" tag), **Replace** per slot (opens the
    index in "set slot N" mode). Count `<n> slots[ (the built-ins: the first add makes the list)]`.
17. **T7.14 Add presets** (opens the index at its root: folder 0 JUNO, 1 FM) and **T7.15 Refresh**.
18. **T7.16 Index browser**: title "Add to the first empty <LIST> slot:" or "Replace <LIST> slot N with:", path
    (+ "(the index is full: the rest is left out)"), **Up** (to `up`), **Close**, rows: folder (opens) or preset with
    **Add** / **Set slot N** → `cmd preset=<k>:add:<gen>:<folder>:<row>` or `cmd preset=<k>:set:<gen>:<folder>:<row>:<slot>`;
    the answer is polled from `/presets` `msg {seq, text}` for ~5 s (FULL/LOADING/NOT shown as errors).
    **Previous / Next** paging (50) with `a-b of total`. If the index generation changes ("the card changed: the index
    is new, opened again at its top"). Rename/delete/save stay in the Presets tab.

---

## T8. Presets (data: `GET /lists` + `GET /um` every 2 s while on this tab)

### JUNO list (`lists.juno.list[] {slot, used, name, found}`)
1. **T8.1 Rows**: PAT slot, patch name ("(empty)"; red when `found:false`), **Rename** (prompt) →
   `cmd juno=ren:<s>:<name>` (`:`/tab → space), **Up** (slot > 0; swap with the slot above) → `cmd juno=swap:<s-1>:<s>`,
   **Delete** (confirm "Delete JUNO slot N?") → `cmd juno=del:<s>`. Empty list: "empty: PAT picks the factory patches".
2. **T8.2 Save current**: voice select (voices playing JUNO from `lists.voices[] {v, m, pat}`: "voice v (PAT p)", or "no
   voice plays JUNO"), name text maxlength 23, **Save to the list** → `cmd juno=save:<v>[:<name>]` (first empty slot,
   with its six knobs CUT RES ENV ATK DEC REL). File: `/.rytm/juno/<project>.txt`.

### 6-OP FM list
3. **T8.3 Rows**: same Rename/Up/Delete with `fm=` (`fm=ren`, `fm=swap`, `fm=del`). Empty: "empty: PAT picks the 96 ROM
   voices".
4. **T8.4 Save current**: voice select (voices playing FM) + **Add its ROM voice to the list** → `cmd fm=save:<v>` (no
   name). Note: while the list is empty PAT picks the 96 ROM voices; once it has one, PAT picks from the list.

### User machine presets (per assigned slot from `/um` slots with an id)
5. **T8.5 Slot block** `U<n> <name> <id>` + `<presets> in the PRE list` (`pre_ok`) or "scanning"; files listed via
   `GET /fs/ls?path=/PRESETS/<id>` (`*.txt` and `*.<pre_ext>`, name order) with size. Empty: "no presets
   (/PRESETS/<id>/)"; none assigned: "no user slot assigned in this project".
6. **T8.6 Save current** (enabled when the slot is READY) → prompt name → `cmd um=save:<n>:<name>`.
7. **T8.7 Rename** (file) → prompt (keeps extension) → `POST /fs/mv`, then `cmd um=presets`.
8. **T8.8 Delete** (file) → confirm "Delete preset <file>?" → `POST /fs/del`, then `cmd um=presets`.
- Note: `<name>.txt` holds `P<n> <value>` lines; the PRE knob picks them in name order.

---

## T9. Project (bundles)

- **T9.D0** Note shown only when feat project is **missing** ("This box reports no project name…").
1. **T9.1 unused sampler takes** checkbox (default on) → `takes=1|0` on every export.
2. **T9.2 Refresh** → projects, bundles, job status.
3. **T9.3 Projects table** (`GET /bundle/projects`; current first, then by last use): Project (`rytm` name, ` *` current,
   "imp." imported, `(key)` when different), Files, Size, Last used (date or `#<used>`).
   - **T9.4 Download** → `POST /bundle/export {key, dest:"browser", vol, takes}`; when the job reaches SERVE the page
     downloads it: service worker `/bundle-sw.js` (scope `/bundle-dl/`, streaming, needs a secure context, token handed
     via postMessage) else in-page Blob from `GET /bundle/zip?off&len=65536` (refused above 1 GB: "Use To card").
   - **T9.5 To card** → same with `dest:"card"` (`/Bundles/`).
   - **T9.6 Rytm file…** (file picker) → uploads to `/Bundles/Rytm/<key><ext>` (mkdir -p first); message "the Rytm file
     goes into <key>'s next export".
   - **T9.7 Delete** (not on the current project) → confirm "Move the Sidecar files of <name> (<n> files) to the
     trash? Its samples stay on the card…" → `POST /bundle/delete {key, confirm:key}`.
   - No "To USB" button: export to a stick is compiled out (`dest:"usb"` path still in the code).
4. **T9.D1 Job row** (`GET /bundle/status` every 0.5 s while running, 3 s on the tab): `<job> <key>`, bar, phase text
   `PHASE NN % · <done> of <total> · WAITING (PLAYING|RECORDING)`; **T9.8 Cancel** → `POST /bundle/cancel {x:1}`
   (hidden in DONE/FAILED/CANCELLED/SERVE/READY). Message from `st.msg` (incl. "the last run stopped in …" after a reset).
5. **T9.9 Import summary panel** (on READY or import DONE; `GET /bundle/plan`):
   - "to slot" select (slot-keyed cards): `NNN <name|(empty)|->[ · N Sidecar files][ · the Rytm's current project]`,
     current project disabled, "pick a slot" when none → step text and name update on change;
   - "as" name text maxlength 23 (disabled when the slot has a Rytm name); clash note;
   - (display) new on the card (bytes, files), already on the card, moved (files under /Samples/Projects), contents
     (samples, songs, patterns), missing, notes/warnings, the Rytm step (what to load with Transfer / SAVE TO);
   - machines checkboxes `U<n> <name> <ver> <action>` (editable for install/side-by-side/left out) → `skip` bitmask;
   - replace checkbox ("replace its Sidecar files (they go to the project trash, restorable)" in slot mode; "replace the
     one on the card (it is backed up first)" on a clash);
   - **Import** → `POST /bundle/import {name, mode: replace|new, packages:1, skip, slot}` ("pick the slot it goes to");
     **Cancel** → `/bundle/cancel` then `/bundle/finish`; DONE screen: **download it** (the Rytm file) and **OK** →
     `POST /bundle/finish {x:1}`.
6. **T9.10 Import a bundle…** (file picker .zip/.sidecar.zip) and **T9.11 drop target** on the bundles list → renames
   to `*.sidecar.zip`, uploads to `/Bundles/incoming` (T10.U), then `POST /bundle/verify {path}`. Non-zip refused.
7. **T9.12 Bundles on the card** (`GET /bundle/list?src=card`): Bundle (+ "(incomplete)"), Size, Date, **Import**
   (not for incomplete) → `POST /bundle/verify {path}`, **Delete** → confirm → `POST /bundle/remove {path}`.
8. **T9.13 USB stick picker** (`GET /usb/status`): select `<name> · <free> free|free not counted` + **Eject** →
   `POST /usb/eject {vol}` (no confirm); else "no USB stick (FAT32, in a blue port)". Stick bundles
   (`GET /bundle/list?src=usb&vol=`): **Import** / **Delete** as T9.12 (searches /SIDECAR and the root).
9. **T9.14 Trash** (`GET /bundle/trash`, newest 64 kept): Project, Was (key), Why, Files, Date;
   **Restore** → prompt "Restore <key> to (blank: where it was; or a slot 1..128):" + confirm "If that slot has Sidecar
   files, move them to the trash first? (Cancel: refuse instead)" → `POST /bundle/trash/restore {id[, to:"@NNN"][,
   replace:1]}`; **Remove…** → confirm (cannot be undone) → `POST /bundle/trash/remove {id, confirm:id}`;
   **T9.15 Empty…** → confirm → `POST /bundle/trash/empty {confirm:"EMPTY"}`. Outcome 1.2 s later from
   `GET /bundle/prjslot .last`.
- Notes: export runs on core 0 piecewise; while the Rytm plays it only reads slowly, while recording it waits; import
  never touches the Rytm; slot mode since 0.3.0; Delete keeps samples; USB-stick export disabled in this version.

---

## T10. Files (data: `GET /fs/ls?path=` → `{path, entries:[{n,d,s,t,ro}], free, total, more}`)

1. **T10.1–T10.8 Go to** buttons: `/`, Samples, .rytm, Plugins, Recordings, GRANULAR*, WAVETABLES*, MULTISAMPLE*
   (* = `POST /fs/mkdir?p=1` first: "made if missing").
2. **T10.D1 Free** (display) `<free> free of <total>`.
3. **T10.9 Breadcrumbs** (one button per path part).
4. **T10.10 Up**; **T10.11 New folder** (prompt, no `/`) → `POST /fs/mkdir?path=`; **T10.12 Refresh**.
5. **T10.13 Upload files** (multiple) and **T10.14 Upload folder** (`webkitdirectory`, whole tree: folders first via
   `mkdir p=1`, then files in name order; one progress row for the folder + per-file rows, files of big trees vanish
   2 s after done; **Retry failed (N)** button after partial failure).
6. **T10.15 POOL bank** select A..H (kept in `localStorage["sidecar.fsbank"]`) for +SMP/+WT/+INST.
7. **T10.16 show hidden** checkbox (kept in `sidecar.hidden`); hidden count row "N hidden (dot-files): tick show hidden".
8. **T10.17 Sort** by Name / Date header buttons (folders always first; kept in `sidecar.fssort`; default date newest).
9. **T10.18 Rows**: name (folder → opens), 🔒 (`ro=1`: boot files / restore backup, read-only) or "kept" (`ro=2`:
   Samples, Plugins, .rytm), Date, Size; "more entries not shown" when `more`. Actions:
   - **+SMP / +WT** (WAV/AIF/AIFF) and **+INST** (.sfz/.elmulti) → `cmd pool=<smp|wt|inst>:add:<bank>:<path>` (path ≤159);
     answer from the log: SET → "-> <LIST> <row>", IN POOL "already in <row>", READING, BANK FULL "choose another POOL bank".
   - **Fill bank** (folders) → prompt `smp C` style (list smp|wt|inst + bank A..H; inst refused) →
     `cmd pool=<k>:fill:<B>:<dir>`; "cannot fill" answer → "not a folder, or the list is locked".
   - **Download** (files) → `GET /fs/get?path&off&len` 64 KB pieces, progress with speed, Cancel; saved as a Blob.
   - **Rename** (not ro) → prompt → `POST /fs/mv?path&to`. **Delete** (not ro) → confirm ("a folder: only when empty")
     → `POST /fs/del`. Changes in /Plugins also run `um=rescan`.
10. **T10.19 Drop target** (the list): files and/or folders (folders read via `webkitGetAsEntry`, recursive).
- **T10.U Upload mechanics** (shared by T6.2, T9.6, T9.10): junk skipped (.DS_Store, `._*`, .Trashes, .fseventsd,
  .Spotlight-V100, Thumbs.db, desktop.ini); CRC-32 computed first ("checking N %"), then `POST /fs/put?path&off&total&crc`
  multipart field `f`, 48 KB pieces, answers `ok <off>` / `done <size>`; 409 `expected <off>` resumes (≤6); network/503
  retried after 0.5/1/2 s; on failure `<path>.part` deleted (except 403/507); one queue item at a time; per-row
  Cancel → Dismiss; progress `NN % · x MB/s`.
- Note: uploads into GRANULAR (and one level below), WAVETABLES, MULTISAMPLE are in the machines' browsers at once.

---

## T11. Log & console (data: `GET /log?since=<offset>` every 0.8 s; first line `start end`)

1. **T11.1 Command** field (placeholder "a console command, e.g. notemach=0:plaits, um, sendfx"; Enter sends).
2. **T11.2 Send** → `cmd <text>` (a leading `:` is stripped; field cleared); echoed `> :<cmd>`, refusals `! <reason>`.
3. **T11.3 hide the periodic stats lines** checkbox (default on): hides lines matching
   `rytmob: Nms IN | engine: engine: fifo | sidecar: <x> alt | midigadget:` and display/touch 10 s lines.
4. **T11.4 follow** checkbox (default on): auto-scroll when already at the end.
5. **T11.5 Clear** (page-local).
6. **T11.D1 Size** (display) `<end/1024> KB logged`.
7. **T11.D2 Log view** (display): up to 3000 lines; lines with ERROR/error/fail/fault/warn in red; a gap shows
   "... (N bytes not shown)". Log lines also feed tiles (T1.D2) and the pool/fill answers (T7, T10).
- Note: commands are the serial console's; each is logged by the Pi as `web: command`.

---

## T12. About

- **T12.D1** (display, refreshed every second while open): Version `<version> (<commit>[-dirty])`, Host `<host>.local`,
  Address `ip`, Uptime `h h m min`, Link, USB-C (`gadget`), Built, Circle, Web (`requests · slowest maxus · commands`).
- Static note on the core layout (core 0 network/USB/card, cores 1–2 voices and send FX, core 3 control).
- No controls.

---

## Appendix A. Page-local state (localStorage)
`sidecar.tab`, `sidecar.rec` ({ch, mode, bits, name}), `sidecar.recsort`, `sidecar.fssort`, `sidecar.hidden`,
`sidecar.fsbank`, `sidecar.pool`, `sidecar.poolbank`, `scPairClient`, `scPairSecret`. The LFO brush and the Record
"Start and stop" mode are never sent to the device.

## Appendix B. /status fields with no UI on this page
`ins.c[]` (voice/bus INSERT chains: 2 slots + POST EQ + sends each), `ins.out[]` (OUT route/level/pan/width per
voice), `ins.amp`, `ins.measure`, `ins.trim`, `ins.route3`, `ins.mfx.peq`, `muted`, `stream` (per-volume streaming
voice counts), `sdtest.voices/voicesRec/streams`, `inst.v[]` details, `blackbox`, `usbhalt`, `usbmidi`, `md`, `cpu`
(beyond mhz/budget), `idle`, `stall`, `gaps`, `mb`, `mbBoot`, `slowSx`, `outDiag`, `store`, `core0`, `pair`,
`touchtest`, `ctlwait`, `wifi` (the page uses `/wifi/status` instead), `play.level` is shown but not settable.

## Appendix C. Dead or hidden code paths
- `parseDevState()` (console-answer parser) is defined and never called.
- Project export `dest:"usb"` handler exists; its button is compiled out.
- `Pending` class (LFO) and the inline `pend` object are two implementations of the same pending model.
