# Sidecar 0.4.4 web API (extracted from the served `index.html`)

Source: `index.html` (inline JS, build 0.4.4 / 05c4818), plus `GET /bundle-sw.js`, plus read-only GETs against
`http://169.254.61.60` on 2026-11-13. Server: `CHTTPDaemon/0.03 (Circle)`, `Connection: close`, gzip with
`Accept-Encoding`. Where a shape is marked **(live)** it was seen on the device; **(JS)** means it is inferred from
how the page reads it (fields the page ignores are not listed).

## 0. Transport rules (apply to every endpoint)

| Rule | Detail |
|---|---|
| Concurrency | Pi serves **4** connections (`MaxWorkers`); a 5th gets **HTTP 503 "busy"**. The page wraps `window.fetch` to allow **max 2 in flight** and retries 503 after 0.3/0.6/1.2 s. `/fs/*` and Wi-Fi POSTs retry 503 / network errors after 0.5/1/2 s. |
| Auth header | `X-Sidecar-Auth: <token>` on every same-origin request once paired. Header name must keep its case (Circle's daemon matched header names case-sensitively; the page passes a plain object, not `Headers`, so Chrome does not lowercase `Content-Type`). |
| Form POSTs | `Content-Type: application/x-www-form-urlencoded` (exact case), body `URLSearchParams`. |
| Same-origin check | Changes must come from the page's own origin; a refusal is **HTTP 403** (or 400 for `usbmode=overbridge`). |
| Open (no token) | `GET /`, `/status`, `/health`, `/log`, `/pair/status`, `/bundle-sw.js`, `POST /pair`, `/pair/resume`, `/pair/show`. Everything else is gated when the pairing gate is `on`/`fixed`. |
| **"Not paired" detection** | Gated endpoints answer **HTTP 200** (sometimes 401) with response header **`X-Sidecar-Pair: required`**. Body: JSON endpoints → `{"ok":false,"code":401,"pair":true,"wait":0,"error":"not paired: enter the pairing code …"}` **(live)**; text endpoints (`/fs/*`) → `401 not paired: …` **(live)**. Always check the header first, never just `r.ok`. |
| Page's reaction | The fetch wrapper: if `X-Sidecar-Pair` is present and the request's pairing generation `gen === PAIR.gen`, call `pairLost()` → clear token, show dialog, run `pairBoot()` (at most once per 5 s). Requests sent under an older `gen` are ignored (prevents a late refusal from undoing a fresh pairing). While unpaired (`gate !== "off" && !token`) all pollers stop; only `/pair/status` ticks every 5 s. |

## 1. Files: `/fs/*`

All `/fs/*` **POSTs** answer plain text `"<code> <message>"` (`fsPost`): the page parses `^(\d{3})\s*(.*)$` and treats
the leading number as the real status (HTTP status may be 200 even when the text says 4xx). POSTs have **no body**
(params are in the query string) except `/fs/put`.

### GET `/fs/ls?path=<abs path>` — gated
Text body; JSON when the first char is `{`, otherwise an error line like `404 …` / `401 …`. **(JS)**
```json
{ "path": "/Samples",            // canonical path (page uses it as the new cwd)
  "entries": [ { "n": "kick.wav", // name
                 "d": 0,          // 1 = directory (page sorts with b.d - a.d, so number/bool)
                 "s": 123456,     // size bytes (files)
                 "t": "2026-10-27 14:32", // local date "YYYY-MM-DD HH:MM", may be "" / absent
                 "ro": 0 } ],     // 0 normal, 1 = boot file / restore backup (read-only, lock icon), 2 = the Sidecar's own folder (no rename/delete)
  "free": 63206047744, "total": 63847792640,  // bytes of that volume (optional; shown "X free of Y")
  "more": true }                  // listing truncated
```
Volumes: SD is `/`; mounted drives appear as `/USB`, `/USB2`, `/USB3`, `/NVME` (e.g. `/USB/Recordings`). Dot-files are
returned; the page hides `n[0]==="."` unless "show hidden".

### GET `/fs/get?path=<p>&off=<n>&len=<n>` — gated
Raw bytes of that range. Page uses `len = min(65536, size-off)`; empty body before `size` = error "file ended early".
Non-OK → text error. One buffer per request (64 KB is the daemon's practical max).

### POST `/fs/put?path=<p>&off=<n>&total=<size>&crc=<crc32>` — gated
`multipart/form-data`, one field **`f`** = `file.slice(off, off+49152)` with filename. `crc` = zlib/IEEE CRC-32 of the
**whole** file, unsigned decimal. Written to `<p>.part`, renamed when complete.
- `200 ok <nextOff>` → continue from `nextOff`.
- `200 done <bytes>` → finished.
- `409 expected <off>` → resume at `off` (page gives up after 6 resumes).
- `403 …` / `507 …` (no space) → fatal; other 4xx fatal; on failure (except 403/507) page POSTs `/fs/del?path=<p>.part`.
Whole-file retries: 3 (0.5/1/2 s). Uploads are one-at-a-time (queue), and pause `/status`, `/log`, Wi-Fi polling.

### POST `/fs/del?path=<p>` — gated
Deletes a file, or a folder **only when empty**. Reply `200 <msg>`. (Takes are deleted file-by-file, then the folder.)

### POST `/fs/mv?path=<from>&to=<to>` — gated
Rename/move; both absolute. Reply `200 <msg>`.

### POST `/fs/mkdir?path=<p>[&p=1]` — gated
`p=1` = make parents / no error if it exists (used for `/Bundles/incoming`, `/Bundles/Rytm`, folder uploads). Without
`p=1`: plain mkdir (New folder button). Reply `200 <msg>`.

Folder upload = `mkdir?p=1` for every dir depth-first, then `/fs/put` each file. Junk names skipped: `.DS_Store`, `._*`,
`.Trashes`, `.fseventsd`, `.Spotlight-V100`, `Thumbs.db`, `desktop.ini`.

## 2. POOL

### GET `/pool?l=<smp|wt|inst>&b=<0..7>[&u=1]` — gated, JSON **(JS)**
```js
{ st:   { project: "NAME", ready: true,
          smp:  { n: 37, locked: false, ro: false, why: "" },   // per list: row count, locked (file unreadable), read-only (newer Sidecar's file)
          wt:   {…}, inst: {…} },
  bank: { bank: 2, locked: false,
          rows: [ [row, type, name, state, path, used, users, size, members, ch, ram], … ] },
  ram:  { used, tables, budget, pct },          // shown "used+tables of budget (pct %)"
  // only with u=1:
  unused: [code, …],   // row codes: bank = (c>>7)&7, row = c&127  -> "C004"
  warn: "text" }
```
Row tuple: `row` 1..127 (000 = OFF, implicit), `type` `"sample"|"instrument"|…`, `name`, `state` one of
`EXACT MOVED MISSING CHANGED PENDING UNVERIFIED INPUT BUILT-IN`, `path` (abs), `used` (times played in project),
`users` (sounds referencing it), `size` bytes, `members` (instrument sample count), `ch` 1=M / 2=ST / 0 unknown,
`ram` (always-RAM flag). Row label = `"ABCDEFGH"[bank] + pad3(row)`. Max path length for the POOL: **159 chars**.

### Pool verbs (all via `POST /cmd` `c=pool=…`, see §9) — answers come back **in the log**, not the HTTP reply
`K` = `smp|wt|inst`, `B` = bank letter `A..H`, `ROW` = e.g. `C004`.

| Command | Meaning |
|---|---|
| `pool=K:add:B:/abs/path` | Put file in first free row of bank B (`.wav/.aif/.aiff` → smp or wt; `.sfz/.elmulti` → inst) |
| `pool=K:fill:B:/abs/dir` | Fill bank B's empty rows from a folder, name order (smp/wt only) |
| `pool=K:replace:ROW:/abs/path[:yes]` | Replace a row's file; `:yes` confirms a row in use |
| `pool=K:unload:ROW[:yes][,ROW[:yes]…]` | Unload rows; page batches into lines ≤190 chars (console limit 192) |
| `pool=K:accept:ROW` | Accept a CHANGED file's new content |
| `pool=K:undo` | Undo the last edit (one level) |
| `pool=K:shown:B` | Tell the device which bank the view shows (sampler takes go there) |

No `clear`/`move`/`swap` verb exists for pools in this page (swap/del/ren exist only for JUNO/FM lists, §5).

Log answers (match `\bpool: K([ :].*)$`), e.g. `pool: smp C004 /x.wav: SET`, `pool: smp: 2 unloaded, refused: IN USE: REPLACE?`,
`pool: smp: undone`, `pool: smp bank C: filling from /x`, `… cannot fill …`. Result suffixes (`": " + R`):
`IN USE: REPLACE?` `PLAYING: STOP FIRST` `NOT FOR THIS POOL` `POOL LOCKED` `NO SUCH FILE` `NO SUCH ROW` `000 IS OFF`
`BUILT-IN` `BANK FULL` `IN POOL` `READING` `BUSY` `EMPTY` `SET`. The page arms a log waiter before sending and waits ≤6 s
(`logAnswer`), so a replacement UI must tail `/log` to learn the outcome.

## 3. Log: GET `/log?since=<byteOffset>` — open (no token)
`text/plain`. **(live)**
```
<start> <end>\n          // first line: byte offsets in the log ring
<raw text from start to end>
```
- `since=0` → returns the last ~64 KB (`start` = end-65536 approx). Page sets `since = end` after each read.
- If `start !== since` (and since≠0) the ring overran: page prints `... (start-since bytes not shown)` and drops its partial line.
- Body may end mid-line: page keeps the trailing fragment (`partial`) and prepends it next time.
- `since` beyond end / older than ring → server clamps (`since=999…` returned `start` = ring start).
- Poll every **800 ms**; paused during uploads / Wi-Fi join / while unpaired (page doesn't fetch then, though `/log` is open).
- Line format: `Mon DD HH:MM:SS.cc <module>: <text>`. 1 Hz stats lines (`rytmob: …ms IN`, `engine: engine: fifo …`,
  `sidecar: rytm alt …`, `midigadget:`) feed the tiles (CPU per core, FIFO min/max, OB IN rate/gap/lost) and are
  hideable; `display:`/`touch:` 10 s lines are "periodic". Lines with ERROR/fail/fault/warn are red.
- Command answers (pool, etc.) are matched only on reads after the first (`since0 !== 0`).

## 4. Recorder

### Commands (`/cmd`, §9)
| Command | Meaning |
|---|---|
| `rec=ch:<ids,comma>` or `rec=ch:none` | Channels (sent only when idle) |
| `rec=bits:24` / `16` | Bit depth |
| `rec=name:<0-24 of A-Za-z0-9_->` | Take prefix; empty = project name |
| `rec=vol:SD|USB|USB2|USB3|NVME` | Destination (sent only on user click) |
| `rec=start` | Manual record |
| `rec=arm` | Arm: Rytm PLAY starts, STOP ends |
| `rec=stop` | Stop / disarm |
| `rec=del:<take>` | exists per a JS comment only; the page itself deletes takes through `/fs/del` |
| `play=start:<takeId>/<nn>` | Play channel file `nn` (the `NN_` prefix of `NN_<name>.wav`) of a take into Rytm MAIN; takeId `take_004` or `USB:take_004` |
| `play=stop` | Stop playback |

Channel ids: 0 MASTER (stereo); 1 MAIN L, 2 MAIN R, 3 BD, 4 SD, 5 RS/CP, 6 BT, 7 LT, 8 MT/HT, 9 CH/OH, 10 CY/CB,
11 AUDIO IN L, 12 AUDIO IN R; 13..20 Sidecar voices 0..7 (`VNAME = BD BT SD LT CH/OH MT/HT CY/CB RS/CP`);
21 FX1 (st), 22 FX2 (st), 23 PRE pair (st), 24 POST pair (st). Data rate = Σ(1 or 2) × bits/8 × 48000.

### `/status.rec` **(live)**
`state` 0 idle / 1 armed / 2 recording / 3 closing files; `arm` 0/1; `ready` 0 = recording off (recbuf=0 or no card);
`bits`; `prefix` (take name); `take` (current or last take id); `ch` [ids]; `frames` (÷48000 = seconds);
`bytes` (KB written); `drops` (blocks dropped), `silence` (samples ÷48 = ms as silence), `outShort`; `cardKBps`,
`needKBps`, `worstWriteMs`, `writes`; ring: `ringMs`, `ringUsed`, `ringMax`, `ringSlots`; `freeMB`, `totalMB`,
`freeKnown`, `vol`, `volOk` (dest mounted), `abandoned`, `speedKBps` (bench or default), `speedMeasured`, `loadPct`,
`warnPct` (70), `error`, `peak[25]` (0..1000 per channel id, ≥990 = hot).

### `/status.play` **(live)**
`state` (2/3 = playing), `take`, `ch` (channel name as in file, e.g. `MASTER`), `takeI`, `takes`, `chI`, `chs`,
`posMs`, `lenMs`, `level`, `underruns`, `error`.

### Takes listing
No dedicated endpoint: `GET /fs/ls?path=/Recordings` (and `/<VOL>/Recordings` per mounted drive) → dirs = takes
(newest 50 by `t`), then `/fs/ls` each take → `NN_<channel>.wav` files. Folder name `<name>_YYYY-MM-DD_HHMM[_2…]`
(needs `/time`), else `<name>_take-001`. Download via `/fs/get`, delete via `/fs/del` files then folder.
The list is refreshed when `rec.state` goes back to 0.

## 5. `/lists`, `/presets`, `/um`

### GET `/lists` — gated, JSON **(JS)**
```js
{ juno: { list: [ { slot: 0, used: true, name: "PAD 1", found: true } ] },
  fm:   { list: [ … ] },
  voices: [ { v: 3, m: "JUNO", pat: 12 } ] }   // which Sidecar voice plays which machine, its PAT
```
Edits via `/cmd`: `juno=save:<voice>[:<name>]`, `fm=save:<voice>`, `<juno|fm>=del:<slot>`, `<juno|fm>=swap:<a>:<b>`,
`<juno|fm>=ren:<slot>:<name>` (`:` and tab replaced by space).

### GET `/presets?k=<juno|fm>&f=<folder>&o=<offset>&n=<count>` — gated, JSON **(JS)**
- `f=-1` → the project's list: `{ rows: [[name, flags]], o, builtin: bool, msg: { seq, text } }` (flags bit 2 = used slot).
- `f>=0` → the card index folder (JUNO root f=0, FM root f=1): `{ ready, gen, title, full, up, total, o,
  rows: [[name, flags]], kids: [folderId per row] }` (flags bit 1 = folder). Page pages 50 rows.
- Add/set: `/cmd` `preset=<k>:add:<gen>:<folder>:<row>` or `preset=<k>:set:<gen>:<folder>:<row>:<slot>`; result = the
  next `/presets?f=-1` whose `msg.seq` changed (page polls 12×400 ms). If `gen` changed the index was rebuilt.

### GET `/um` — gated, JSON array of tagged objects **(JS)**
- `{t:"plugins", n, dir, scanning, project, block_ns, prints:"rytm"|"waiting"|…, state_limit}`
- `{t:"plugin", id, name, ver, file, size, fp, image, bss, state, cpu, ns, blocks, slots:[n], fit, why, status, target}`
- `{t:"slot", slot:1..5, state:"EMPTY|READY|MISSING|BAD|NO_ROOM|…", id, name, ver, fp, want_fp, want_name, src:"saved|sounds|inherited|imported|empty|none", updated, mixed, unknown, collision, ns, blocks, pre_ext, pre_ok, presets}`
- `{t:"mem", k:"code|data|state|sd", used, size}`
Commands: `um=assign:<slot>:<id>`, `um=clear:<slot>`, `um=put:<slot>:<id>:<a.b.c>[:<name>]` (`-:0.0.0` = empty),
`um=empty`, `um=rescan`, `um=save:<slot>:<name>`, `um=presets`. Packages = `.rmp` uploaded to `/Plugins`;
presets live in `/PRESETS/<id>/` (renamed/deleted through `/fs/mv` / `/fs/del`).

## 6. Project bundles `/bundle/*` — all gated, JSON
GET = plain; POST = `URLSearchParams` body (**no explicit Content-Type set by `pbJson`**; the browser sends
`application/x-www-form-urlencoded;charset=UTF-8`).

| Endpoint | Body | Reply / use |
|---|---|---|
| GET `/bundle/projects` | – | `[{key, rytm (name), files, bytes, current, used, imported, date}]` — Projects table |
| GET `/bundle/status` | – | `{phase, job, key, done, total, waiting, msg, name, seq, bytes}`; phases `IDLE HASH COLLECT COMMIT SERVE READY DONE FAILED CANCELLED …`; polled 500 ms while running, 3 s on the tab |
| POST `/bundle/export` | `key, dest=browser|card|usb, vol, takes=0|1` | `{ok, msg}`; dest browser → phase `SERVE` then download |
| GET `/bundle/zip?off=&len=65536` | – | raw zip bytes of the served export; **empty body = paused (recorder busy), retry 500 ms**; 404 = export gone |
| GET `/bundle-dl/<name>?size=N` | – | navigation handled by service worker `/bundle-sw.js` (scope `/bundle-dl/`), which streams `/bundle/zip`; page `postMessage({sidecarAuth: token})` to it. Secure context only; else Blob (≤1 GB) |
| GET `/bundle/list?src=card` | – | `[{name, path, size, date, incomplete}]` (card: `/Bundles/…`) |
| GET `/bundle/list?src=usb&vol=<drive>` | – | same array, or `{error}` |
| POST `/bundle/verify` | `path` | `{ok, msg|error}` → starts verify; when `status.phase` = `READY` fetch plan |
| GET `/bundle/plan` | – | `{phase, from:{key, rytm_name}, name, clash, slot, slots:[[name, sidecarFiles, isCurrent]×128]?, rytm_list, rytm:{file,to,size}?, new_bytes, reused_bytes, files:{write,reuse,relocated}, totals:{samples,songs,patterns}, machines:[{slot,id,name,ver,action}], missing:[], warnings:[], step}` |
| POST `/bundle/import` | `name, mode=new|replace, packages=1, skip=<bitmask slot-1>, [slot]` | `{ok, msg|error}` |
| POST `/bundle/finish` | `x=1` | close the READY/DONE screen |
| POST `/bundle/cancel` | `x=1` | cancel running job |
| POST `/bundle/remove` | `path` | delete a bundle file (or `.part`) `{ok, error}` |
| POST `/bundle/delete` | `key, confirm=<key>` | move a project's Sidecar files to project trash |
| GET `/bundle/trash` | – | `[{id, key, name, why, items, date}]` newest first |
| POST `/bundle/trash/restore` | `id, [to=@NNN], [replace=1]` | `{ok, error|msg}` (queued) |
| POST `/bundle/trash/remove` | `id, confirm=<id>` | permanent |
| POST `/bundle/trash/empty` | `confirm=EMPTY` | permanent |
| GET `/bundle/prjslot` | – | `{last}` outcome text of the last trash op |

Upload of a bundle: `/fs/mkdir?path=/Bundles/incoming&p=1`, `/fs/put` as `*.sidecar.zip`, then `/bundle/verify`.
A Rytm project file for the next export: upload to `/Bundles/Rytm/<key>.<ext>`.

## 7. Other endpoints (brief)

| Endpoint | Auth | Detail |
|---|---|---|
| GET `/status` | open | Big JSON, polled every 1 s (≤1 in flight, 4 s timeout). See §8. |
| GET `/health` | open | `{alive, version, commit, dirty, uptime, temp, streaming, rytmMidi, display, underruns, pair:"on|off|fixed", power:{…}}` **(live)** |
| POST `/time` | gated | form `epoch=<unix s>&tz=<minutes east of UTC>` (=-getTimezoneOffset()); sent at load and after pairing (Pi has no RTC; names takes) |
| GET `/pair/status` | open | `{gate:"on|off|fixed", paired, clients, sessions, wait, digits:8, hdr, rng, host}` **(live)** |
| POST `/pair` | open | `code` (8 digits), `name`, `remember=1|0` → `{ok, token, client(8 hex), secret(32 hex)}` or `{ok:false, error, wait}`; no secret when remember=0 |
| POST `/pair/resume` | open | `client, secret` → `{ok, token}` or `{ok:false, stale, error}`; `stale:true` = drop stored creds |
| POST `/pair/show` | open | empty body → `{shown:true}` or `{wait:N}` (code on Rytm for 30 s, 10 s rate limit) |
| POST `/pair/forget` | gated | `{}` → `{ok, error}` unpair this device |
| POST `/pair/revoke` | gated | `{}` → unpair every device |
| GET `/wifi/status` | gated | `{net:"wifi|eth", ssid, ip, up, on, chip, open, cmdline (null or value), scanning, networks:[{ssid, rssi, secured, band, ch}], trialSecs, join:{state:"none|restarting|trying|up|failed", reason:"wrong_password|not_found|no_dhcp|not_started", left}}`; polled every 3 s on Status tab |
| GET `/wifi/scan` | gated | `{ok, error}`; then poll status (~5 s) |
| POST `/wifi/power` | gated | `on=1|0` → `{ok, error}` (effective from next start) |
| POST `/wifi/join` | gated | `ssid, open=1|0, [psk]` → `{ok, error}`; Pi **restarts**; page polls `/wifi/status` every 2 s up to trialSecs+120 s |
| POST `/wifi/forget` | gated | `{}` |
| GET `/midibridge` | gated | `{token, client}` (only this carries them) |
| POST `/midibridge/set` | gated | `on=1|0`, `os=1|0` (allow OS upgrade), `data=1|0` (allow +Drive writes) → bridge state object (as `/status.midibridge`) + maybe `token`, or `{ok:false,error}` |
| GET `/usb/status` | gated | `{present, vols:[{drive, name, free, free_known}]}` |
| POST `/usb/eject` | gated | `vol=<drive>` → `{ok, error}` |
| GET `/` | open | the page; gzip, `Cache-Control: no-cache` |

## 8. `/status` (open) — fields the page uses **(live keys)**

Top-level keys: `host ip uptime link gadget sidecar mac usbHost streaming rytmMidi temp tempWarn clockLow out notes
drone fifoTarget underruns restartUnderruns streams outDiag stall usbMode usbmidi ctlwait gaps slowSx mb mbBoot cpu
idle machines muted src store fx version commit dirty build circle screensaver brightness touchtest display blank
power wifi rec play bundle library fxin lfo blackbox usbhalt poly inst md seqx ins stream sdtest samp asamp stor core0
pair midibridge web`.

| Field | Meaning / UI |
|---|---|
| `boxes[]` | `{key, id (1 Rytm,2 Digitakt,3 A4), n, name, role:"host|waiting|listening|spare|other", on, tracks, voices, params, feat, state}` — header chips; `feat` bitmask gates UI: remoteui 1, project 2, kits 4, patterns 8, sendfx 16, userslots 32, srcview 64, fxin 128, pools 256 (e.g. Pool tab needs 256, Send FX 16) |
| `host`, `ip`, `uptime` | header "sidecar.local · ip · up h:mm:ss" |
| `out` | `"main"` / `"tracks"` — Sound › Output (`out=main|tracks`) |
| `notes` | MIDI notes on/off (`notes=1|0`) |
| `mac` | computer audio on/off (`mac=on|off`); `null` = not in this gadget mode |
| `drone` | -1 off, 0..7 voice, 8 all (`drone=<v|all>`, `drone=off`) |
| `machines[8]` | machine per Sidecar voice (`notemach=<voice>:<plaits|juno|daisy|dsps|dd|fm>`) |
| `fifoTarget` | output FIFO target frames (`fifo=<n>`, min 24 step 8; device clamps; answer = the value) |
| `underruns`, `restartUnderruns`, `streams` | Underruns tile ("glitches while playing"); red if >0 |
| `outDiag` | diagnostics for the output FIFO (not displayed) |
| `stall` | longest control-core stall: `gapUs`, `step` (what ran, e.g. `sdtest`), `over2ms` … (not displayed in this page) |
| `gaps`, `mb`, `mbBoot`, `slowSx` | diagnostic arrays (not displayed) |
| `usbMode` | `{set:"class|overbridge", from:"default|cmdline", runs, modes[], shown:"sidecar|box|switching", boxUp, board}` — USB-C mode (`usbmode=class|overbridge`, confirm dialog) |
| `gadget`, `usbHost` | USB-C tile ("sidecar" = UAC2 12/12 + MIDI, "midi", "0" off; usbHost false = no computer) |
| `streaming`, `rytmMidi`, `link` | Overbridge & Rytm tiles |
| `temp`, `tempWarn`, `clockLow` | Temperature tile (warn ≥80 °C until <75) |
| `power` | Power tile; `warn` text shows a banner |
| `cpu` | MHz, `budgetUs` (CPU tile) |
| `web` | `{requests, maxus, commands, refused, idle, open}` — "This page" tile |
| `src[12]` | per Rytm track `{m: machine, vb: voice byte}` — SRC grid (hidden until vb≥0) |
| `fxin` | `{want, state:"on|off|unsupported", rytm}` (`fxin=1|0`) |
| `fx[2]` | send FX `{type, post, send[12]}` (Send FX tab; `sendfx`, `killfx` commands) |
| `ins.mfx` | master FX `{byp, src:"ret|mix", rep, onmain, lev, trim, gr, s:[{t, p[], l[], v[], send, mix, pair}]×4}` |
| `lfo` | `{n, kit, l:[{tgt, par, pn, np, wav, rate, rn, sync, trig, dep, base, des (hex), ph}]}` |
| `poly`, `inst` | poly tracks rows `{t, v, a, u, d, s, info, own}`; instances `{total, bytes, noroom, v[]}` |
| `seqx` | sequencer extras `{key, scale, qnt, seed, fixed, t:[{t, spd, dir, rnd[4], smod[4], off, x:[{s, rt[7], fx[[c,v],[c,v]], r, lc[[p,cond]], sl[]}]}]}` |
| `screensaver`, `brightness`, `display`, `blank` | Display section |
| `rec`, `play` | §4 |
| `samp`, `asamp` | sampler / auto-sampler state (see §9) |
| `sdtest` | `{state:"idle|running|done|failed|cancelled", progress, phase, have, level 0-2, verdict, writeMBps, readMBps, rand32Iops, rand32P99Ms, rand32MaxMs, mixedMaxMs, aheadMs, voices, …}` |
| `stor` | `{exfat, vols:[{name:SD|USB|USB2|USB3|NVME, state:"mounted|present|ejected|absent|unavailable", fs, totalMB, freeMB, link, model, why, err, busy, pulls}], bench:{state, progress, phase, vol, have, table}}` |
| `library` | `{state:"OFF|LOADING|WALKING|HASHING|READY|FAILED", files, bytes, pct, pending, dups, dupBytes, missing, unreadable, recordings, readOnly, waiting}` |
| `midibridge` | `{on, osUpgrade, dataWrites, state:"off|waiting|connected", port (7330), toRytm, toRytmMsgs, fromRytm, drops, blocked, blockedData, tooLong, junk, rytmFail, …}` |
| `wifi`, `pair`, `bundle`, `store`, `stream` | summaries (page uses `/wifi/status`, `/pair/status`, `/bundle/status` instead) |
| `version`, `commit`, `dirty`, `build`, `circle` | About tab |

## 9. `POST /cmd` — the console line endpoint (gated)

**Body is a single form field `c`**: `c=<url-encoded console line>`, e.g. `c=rec%3Dstart`, `c=pool%3Dsmp%3Aadd%3AA%3A%2FSamples%2Fk.wav`.
(Not `rec=…` as a form key.) `Content-Type: application/x-www-form-urlencoded`. Line limit 192 chars.
Success = HTTP 2xx without `X-Sidecar-Pair`; body is not used. Results appear in the **log** and in the next `/status`
(the page polls `/status` 300 ms after each command and confirms pending UI state, 2 s timeout). Refused: 401/header =
not paired, 403 = not same origin, 400 = malformed (log says `web: /cmd refused`).

Console lines used by the page:
- Sound: `notes=0|1`, `out=main|tracks`, `fxin=0|1`, `mac=on|off`, `usbmode=class|overbridge`, `notemach=<v>:<name>`,
  `drone=<0-7|all>`, `drone=off`, `fifo=<n>`, `brightness=<n>`, `screensaver=0|15|60|240`.
- Sequencer: `seq=poly:<t>:voices=,alloc=reassign|rotate|reset,unison=,detune=,spread=`, `seq=key:<K>:<SCALE>:<off|edit|play>`,
  `seq=seed:<n|free>`, `seq=spd:`, `seq=dir:`, `seq=rnd:`, `seq=smod:`, `seq=rtrg:<t>:<s>:…|off`, `seq=fx:<t>:<s>:<1|2>:<CMD:val|off>`,
  `seq=rndstep:`, `seq=lcond:`, `seq=slide:`.
- FX: `sendfx`, `killfx`, `mfx=stats`, `mfx=reset`, `mfx=byp:0|1`, `mfx=src:ret|mix`, `mfx=lev:<0-127>`, `mfx=trim:<-24..0>`,
  `mfx=<slot>:type:<TYPE>`, `mfx=<slot>:p<k>:<v>`, `mfx=<slot>:mix:<v>`, `mfx=<slot>:pair:0|1`.
  Types: OFF FILTER CRUSH DRIVE EQ COMP DELAY TREMOLO RINGMOD AMP SAT CHORUS COMB SPACE RINGS CLOUD HALO.
- LFO: `lfo=<i>:tgt:<target>`, `lfo=<i>:<key>:<v>` (par, wav, rate, sync, trig, dep), `lfo=<i>:des:<hex>`, `lfo=<i>:pre:<name>`, `lfo=<i>:off`.
- Recorder/player: §4. Sampler: `samp=src:`, `samp=start:<…|thr:<dB>>`, `samp=len:`, `samp=slices:`, `samp=arm`, `samp=stop`
  (`samp.state` 0 idle,1 armed,2 recording,3 captured,4 writing,5 done,6 failed). Auto-sampler: `asamp=src: notes: vel: hold: tail: name: start|cancel`
  (`asamp.state` 0 idle,1 taking,2 writing,3 done,4 failed,5 cancelled).
- Storage: `stor=bench:<VOL>`, `stor=cancel`, `stor=eject:<VOL>`, `stor=free:<VOL>` (count free space).
- SD test: `sdtest=start!`, `sdtest=cancel`.
- Pools / lists / user machines: §2, §5.

## 10. Page structure (tabs, hash-routed `#<tab>`, last tab in `localStorage.sidecar.tab`)

| Tab | Content | Data |
|---|---|---|
| Status | 9 tiles (CPU, FIFO, Underruns, Overbridge, Rytm, USB-C, Temperature, Power, This page), Rytm tracks SRC grid, Wi-Fi, Access (pairing), Rytm MIDI bridge, SD card speed, Storage (+library line) | `/status`, `/log` stats lines, `/wifi/*`, `/pair/*`, `/midibridge` |
| Sound | MIDI notes, Output, IN L/R source, Computer audio, USB-C mode, Machine per voice, Drone, FIFO target; Poly tracks; Sequencer; Display | `/status` + `/cmd` |
| Send FX (feat sendfx) | 2 send FX bars; Master FX 4 slots | `/status.fx`, `ins.mfx` |
| LFO | 8 LFO cards (target, wave, rate, retrig, depth, drawn design) | `/status.lfo` |
| Record | Record/Arm, time, mode, bit depth, destination, take name; Channels; Takes (play/download/delete); Sample; Auto-sampler | `/status.rec/play/samp/asamp`, `/fs/*` |
| User machines | U1..U5 slots, packages, memory, slot list import/export | `/um`, `/fs/put` to `/Plugins` |
| Pool (feat pools) | lists SAMPLES/WAVETABLES/INSTRUMENTS/JUNO/FM, banks A–H, rows, RAM bar, unload/undo/replace picker | `/pool`, `/presets`, `/cmd`, `/log` |
| Presets | JUNO list, 6-OP FM list, user machine presets | `/lists`, `/um`, `/fs/ls /PRESETS/<id>` |
| Project | Projects (download/to card/Rytm file/delete), bundles on card, USB stick, trash | `/bundle/*`, `/usb/*` |
| Files | breadcrumb browser, upload files/folders (drag&drop), new folder, rename, delete, +SMP/+WT/+INST, Fill bank | `/fs/*`, `/cmd pool=` |
| Log & console | live log, command input (`:` prefix stripped → `/cmd`), hide stats, follow | `/log`, `/cmd` |
| About | version, host, address, uptime, link, USB-C, build, Circle, web stats | `/status` |

Pairing dialog overlays everything while unpaired; localStorage keys `scPairClient` (8 hex), `scPairSecret` (32 hex).
Other localStorage: `sidecar.rec`, `sidecar.recsort`, `sidecar.fssort`, `sidecar.hidden`, `sidecar.fsbank`,
`sidecar.pool`, `sidecar.poolbank`.
