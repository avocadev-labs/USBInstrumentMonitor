# Sidecar 0.4.4: storage and power architecture (facts for the macOS companion)

Scope: Sidecar 0.4.4 (build `05c4818`, `"circle":"Circle 51.1.1"` in `tmp/s1.json`), Pi 4B in our setup.
Bare-metal Circle firmware: no Linux, SSH, systemd or umount. Evidence is `path:line` or a short quote.
Abbreviations:
- `DOCS` = `~/Documents/Research/AnalogRytm/Firmware/trigcondition__sidecar-expander`
- `D` = `DOCS/src/content/docs` (current 0.4.x docs; the `0.2/` and `0.3/` folders are old versions)
- `API` = `~/github/SidecarWeb/.claude/worktrees/first-version/docs/API.md`
- `PAGE` = `tmp/pi-page/index.html` (the Pi's own page, 0.4.4)
- `CARD` = `~/Music/Music Production/Hardware/Analog Rytm/Software/Sidecar 0.4.4/SIDECAR card backup 2026-11-13`
- `S1` = `~/.claude/jobs/eb3321b7/tmp/s1.json` (a live `/status` captured 2026-11-13, no USB drive plugged in)

---

## A. Firmware source and licence

- **The source is public.** `DOCS/README.md:144`: "The source is public: [sidecar-firmware] (the Sidecar engine…)" →
  `https://github.com/trigcondition/sidecar-firmware`. Checked with `gh api` on 2026-11-13: `private:false`,
  `visibility:public`, licence `GPL-2.0` (SPDX), last push 2026-11-13. Not cloned.
- **Licence:** our code is "GPL version 2 or (at your option) any later version" (`DOCS/README.md:133`). The Pi binary
  links Circle (GPLv3), so the binary "as a whole is distributed under the terms of the GPL version 3"
  (`DOCS/README.md:134`; also `D/developers/building.md:22`).
- **Not available locally.** None of the 34 checked-out repos under `~/Documents/Research/AnalogRytm` has the engine
  source (no `kernel.cpp`, no C/C++ that uses Circle). The only `.cpp` hit for "circle" is an unrelated VST UI
  (`Firmware/xerydian__elektron-emu/Model-Cycles/source/vst/CyclesUI.cpp`). The repos:
  - Audio-Overbridge: MartinNeifert__overbridge-scenes, dagargo__overwitch
  - Documentation: Elektron-Official, _notes, genosdk__analog-rytm-mkii-research
  - Editors: Alina-sul__kitsmith, dagargo__elektroid, nerdprojects__midiator
  - Firmware: bandersong__analog-rytm-chop, bandersong__chopshop, elekloader__elekloader, ethernet8023__rytm-fw-re,
    gdeo607__rytm1_mods, hugz202__AE-analog-rytm-mods, mischa85__elektron-firmware-tool, trigcondition__analog-emu,
    **trigcondition__sidecar-expander** (docs/site only), xerydian__elektron-emu
  - Libraries: algonormative__rytm-rs, alisomay__petunia-externals, alisomay__rytm-rs, alisomay__rytm-sys
  - MIDI: TheSlowGrowth__Analog-Rytm-Controller, algonormative__analog-rytm-agent-bridge, cannc4__RMix, isyuck__tidalrytm
  - Modwerk: Iced-Cream__rytm-mods-boot-report, Iced-Cream__rytm-mods-src, Iced-Cream__rytm2_mods, _modwerk_site,
    repeat98__modwerk
  - SysEx: CarlColglazier__libre-rytm-sds, bsp2__libanalogrytm, gattis__MIDIDrumToRytmSysex
- **Consequence:** firmware changes are *possible*: the code is GPL, it builds in Docker
  (`D/developers/building.md:14-20`), and it installs as `engine.img` with `sdboot.py install` (`building.md:24`) or by
  swapping the card. In practice that means forking and maintaining a custom engine, flashing it to the user's card,
  and diverging from upstream releases. Upstream contributions are accepted (Iced-Cream's PRs 15/19/20 were merged:
  `DOCS/RELEASE-NOTES.md:103,148`). The PAGE points at the relevant files: `pi/engine/stor_pi.h` (`PAGE:1870`),
  `pi/engine/rec_pi.cpp` (`PAGE:2577`), `fsweb.h` (`PAGE:2587`), and the repo's `docs/STORAGE.md` (`PAGE:1884`).
  These were **not read** (no network beyond the visibility check).

## B. Storage

**Volumes** (`D/using/storage.md:16-20`):

| Name | What | Board |
|---|---|---|
| `SD` | the boot SD card | Pi 4B, Pi 5 |
| `USB`, `USB2`, `USB3` | "USB drives (up to three)" | Pi 4B, Pi 5 |
| `NVME` | an NVMe SSD on PCIe | Pi 5 only |

S1 lists all five. On our Pi 4 the states are SD `mounted` (`FAT32`, `link:"SD HS 4-bit 50 MHz"`), USB/USB2/USB3
`absent`, and NVME `unavailable`.

**Filesystem:** FAT32 with MBR only. "Not mounted in this build: GPT … exFAT" (`storage.md:38-41`). The error text is
"exFAT: FAT32 only in this build" (`storage.md:43`). exFAT is a build flag that is off: "exFAT and GPT are a build
option that is off" (`storage.md:103`), and S1 reports `stor.exfat:false`. Drives with 4 KB logical sectors are
refused (`storage.md:43`). FAT32 limits a file to 4 GB.

**Mounting and hot-plug** (`storage.md:47-51`):
- A USB drive mounts automatically: "It mounts within a second". On the Pi 4 it must be in a blue USB 3 port (the Rytm
  takes a black USB 2 port).
- If a drive is pulled while mounted, the firmware "is unmounted at once; a write in progress can be lost (FAT32 has
  no journal)" (`storage.md:48`).
- Ejected but left plugged: "`stor=rescan` (Pi 4) brings it back; on the Pi 5 unplug and plug it" (`storage.md:49`).
- Re-formatted after a failed mount: "plug it in again, or `stor=mount:USB`" (`storage.md:50`).
- `usbpowerdelay=1500` in `cmdline.txt` helps sticks that are not found (`storage.md:51`).
- NVMe: "looked for once at boot (no hot-plug)", only with `nvme=1`. After `stor=eject:NVME` it "stays listed as
  ejected until the next boot (`stor=mount:NVME` mounts it again)" (`storage.md:58-59`).

**Eject: two entry points**
1. Console `stor=eject:<VOL>` over `POST /cmd c=stor=eject:USB` (`storage.md:48`; `API:308`; PAGE Status tab button
   `PAGE:1908`). It is fire-and-forget: `/cmd` answers `ok` (`D/developers/web-api.md:26`), and the result shows in
   the log and in the next `/status` `stor.vols[]`.
2. `POST /usb/eject` with `vol=<drive>`, which answers `{ok, error}` (`API:238`; PAGE Project tab `PAGE:2185-2186`
   shows `"<VOL> ejected: safe to remove"` or `r.error`). `GET /usb/status` →
   `{present, vols:[{drive, name, free, free_known}]}` (`API:237`). Both are gated.
- Other ways to eject: the touchscreen PROJECT page EJECT and the Rytm PROJECT page T5 (`D/using/projects-bundles.md:80,97,151`).
- What eject does to a running job: the touchscreen EJECT "stops a job on the stick, then unmounts it"
  (`projects-bundles.md:80`). A stick pulled during an import → "the job stops and the card stays exactly as before"
  (`projects-bundles.md:151`).

**Reported state:** `/status.stor = {exfat, vols:[{name, state, fs, totalMB, freeMB, link, model, why, err, busy,
pulls, mountMs}], bench:{state, progress, phase, vol, have, table}}` (`API:281`; `mountMs` seen in S1).

| `state` | Meaning (PAGE `storVolText`, `PAGE:1872-1880`) |
|---|---|
| `mounted` | `fs · free of total · link · model`; `freeMB:null` → "free space not counted (stor=free:VOL)"; `pulls>0` → "pulled without eject N×" (`PAGE:1875`) |
| `present` | "not mounted: `<why>`" (wrong format: GPT, exFAT, 4K sectors) |
| `ejected` | "ejected: safe to remove" (`PAGE:1877`) |
| `unavailable` | "not on this board" (NVME on a Pi 4) (`PAGE:1878`) |
| `absent` | "none" or "none (`<why>`)" |

- The PAGE offers Eject only for a mounted non-SD volume and never while a bench runs:
  `hidden = run || vol.name === "SD" || vol.state !== "mounted"` (`PAGE:1893`).
- **`busy` and `err` are not documented and not shown by the PAGE** (no `.busy` reader in PAGE; UI_INVENTORY lists them
  as unused). Their meaning (and whether eject refuses while `busy`) is in `pi/engine/stor_pi.h`, which we did not
  read. What the docs do say:
  - the bench is "Refused while the Rytm plays, a take plays back, the recorder is armed or records, or the drive is
    not mounted" (`storage.md:77`);
  - bundle jobs on a stick wait while the Rytm plays or records (`projects-bundles.md:149`), and EJECT cancels them;
  - "Record to" "cannot be changed while a take is armed or recording" (`D/using/recorder.md:107`);
  - a take on an unplugged drive "is repaired the next time the drive is mounted" (`recorder.md:109`).
  - No doc says eject is refused during a recording, a sample stream or an upload. **Treat `busy:true` as "do not
    offer eject without a warning", and rely on `/usb/eject`'s `{ok:false,error}` as the firmware's verdict.**
- **The SD card cannot be ejected.** It is the boot drive and "the place of record" (`storage.md:8`), and the PAGE
  hides Eject for SD (`PAGE:1893`). No doc mentions `stor=eject:SD`.
- `stor=free:<VOL>` counts free space (`API:308`). `stor=bench:<VOL>[:MB]`, `stor=last` and `stor=cancel` run the
  bench, which writes temp files and is refused during play or recording (`storage.md:61-79`).

## C. Which features use which volume

| Feature | Volume(s) | Evidence |
|---|---|---|
| Projects, pools, `/.rytm` settings, the black box, the library index | **SD only** | "SD card, which stays the place of record: projects, pools and samples live there" (`storage.md:8`) |
| Sample playback (machines) | **SD only** (0.4.4 docs) | "the machines play samples from the card only" (`storage.md:14`); "Samples stay on the SD card for now" (`projects-bundles.md:152`) |
| Streaming budget | per drive | `/status.stream = {vols:[{vol:SD,stereo:7,mono:14,src:"sdtest"},{vol:USB,stereo:9,…,src:"default"}…,NVME 60/121], forced, want:8}` (S1); `stream` console verb "prints every drive's budget" (`D/using/stereo-out.md:71-75`). It lists USB and NVME, but the docs still say playback is from SD only |
| Sample library index | SD only | "does not index USB drives" (`storage.md:104`) |
| Recorder | SD, USB, USB2, USB3, NVME | `rec=vol:SD\|USB\|USB2\|USB3\|NVME` (`API:131`); "Record to picks USB" → `/Recordings/<take>/` on that drive, listed `USB:<take>` (`recorder.md:103`); "never falls back to the SD card" (`recorder.md:109`); `/status.rec.vol`, `volOk`, `freeMB` (S1) |
| Bundles | import from a stick (its `/SIDECAR` and root); **export to a stick is OFF** | `projects-bundles.md:147-148`; roadmap "Export to a USB stick again" (`D/roadmap.md:98`) |
| Uploads (`/fs/put`) | any path under `/fs`; mounted drives are `/USB/...` | `PAGE:2587-2589` lists takes at `/<VOL>/Recordings` "through /fs (fsweb.h)"; `API:38`. The docs' file browser text is about the card only (`storage.md:85`) |
| Storage bench | any mounted volume | `storage.md:68-71` |

Note: this card's SD is very slow for streaming. `CARD/.rytm/sdtest.txt:2-17` shows `write_mbps=1.21`,
`read_mbps=7.17`, and the verdict "too slow for streaming (1 voices): use RAM mode or a faster card".

## D. Power: shutdown, restart, safe power-off

- **There is no shutdown, halt or reboot command or endpoint** in the docs, the web API, or the page.
  - `D/developers/web-api.md:10-89` lists all endpoints: none is a power action.
  - PAGE has no "reboot", "shutdown" or "halt" verbs (grep).
  - The console verb list (`API:295-310`) has none.
  - The Rytm SIDECAR MENU (WEB UI, USB-C, PROJECT…), the touchscreen Settings (Display, Sound, System > CPU clock,
    Pool), and the key combinations (`D/using/key-combinations.md`) have no power item.
  - "The watchdog test is refused from the web" (`web-api.md:40`).
- **Restarts happen only as side effects:**
  - `POST /wifi/join` "store it and restart the Pi to try it; the previous setting comes back after 90 s"
    (`web-api.md:48`; page polls `/wifi/status` `join.state:"restarting|trying|up|failed"`, `API:230-233`). This
    changes the network config, so it is **not usable as a restart button**.
  - Others: "A planned restart (an install, a setting)" (`D/using/troubleshooting.md:60`); `sdboot.py install` over
    TCP 7310 (dev, needs `sdport` on, and the card has `sdport=0`); the first A4 or Digitakt hello "restarts the Pi
    once" (`D/using/analog-four.md:65`); and the watchdog or a fatal fault reboots (`D/developers/architecture.md:65`).
- **Pulling power is the designed way to turn it off.** The firmware is built to survive power cuts:
  - "Saves are instant, and safe in a power cut" (`storage.md:22-29`), tested on hardware 2026-10-26. Edits hit RAM,
    then are written "as a whole file (written beside the old one, then swapped in)". "At worst the very last edit,
    not yet written, is lost; a file is never half written", and the next boot finishes a cut swap.
  - Bundle import is all or nothing across a power cut (`projects-bundles.md:135`).
  - Recorder: "one file is synced every 2 seconds … After a power cut the next boot repairs the headers"
    (`recorder.md:85`).
  - Black box: survives a power cut, "only the last seconds can be missing" (`troubleshooting.md:64`). The bug-report
    steps even say "switch the Pi off soon after the problem, take the card out" (`troubleshooting.md:67`).
  - `prevboot.txt`: "After a power cut there is no note" (`troubleshooting.md:60`).
- **Unwritten-data indicator:** `/status.store = {files, bytes, ready, unwritten, oldestMs, held, heapFree}`. S1 shows
  `unwritten:0, oldestMs:0, held:0`. These fields are undocumented. Reading them as edits still in RAM (count, age of
  the oldest) fits the RAM-store design in `storage.md:24-29`, but that is inferred. `/status.rec.state`
  (0 idle / 1 armed / 2 recording / 3 closing files, `API:144`) and `blackbox` (`{on, bytes, lost, writes, fails}`, S1)
  are the other things to watch.
- **No "safe to power off" item in `KNOWN-ISSUES.md`.** The power entries there are about supplies (Pi 5 1.5 A on a
  computer port) and "Touch after a warm restart … a power cycle brings it back" (`DOCS/KNOWN-ISSUES.md:30,36`).
  Unrelated but relevant: a Rytm (not Sidecar) bootstrap update at first restart after an OS upgrade: "do not turn the
  power off then" (`D/getting-started/patch-and-flash.md:175`).

## E. Boot

- **SD boot only.** "The Sidecar boots from its SD card" (`storage.md:8`); NVMe: "the SD card stays the boot drive and
  the place of record" (`storage.md:57`).
- The Pi 4 chain on CARD is `start4.elf` → `config.txt` `[pi4] kernel=sdboot.img` + `initramfs engine.img 0x02000000`
  (`CARD/config.txt:51-53`). sdboot "checks and starts engine.img" (`config.txt:49`).
- The Pi 5 starts `kernel_2712.img` from its EEPROM bootloader, "no sdboot on the Pi 5 yet" (`config.txt:26-28`).
- The Pi 4/5 EEPROM bootloader can boot from USB in general, but no doc mentions USB or NVMe boot for Sidecar.
  Settings (`/.rytm`), projects, pools, the library and the black box are hard-wired to the SD volume. Boot-from-USB:
  **unsupported**.
- **The SD card must stay in while running.** It is the place of record and is written continuously: RAM-store saves,
  the 8 MB black-box log (`troubleshooting.md:64-66`), pools and samples. No doc describes running without it.
- **Samples on a separate removable drive while booting from SD:** not supported for playback in 0.4.4
  (`storage.md:14`, `projects-bundles.md:152`, library does not index USB `storage.md:104`). A USB or NVMe drive is
  for recordings, bundle import and the bench. The per-drive `stream` budget exists in `/status`, which hints that it
  is planned. The CARD's `GRANULAR/` and `MULTISAMPLE/` folders (created 2026-11-13 19:44 and 19:49) are user folders
  on the SD card. No doc mentions streaming GRANULAR from USB.

## F. Security

- **Pairing gate** (since 0.3.0): an 8-digit code drawn at every boot and shown on the Rytm (SIDECAR MENU > WEB UI, a
  30 s popup) and on the touchscreen STATUS page (`D/developers/building.md:29`; `D/using/web-ui.md:14-48`).
  - Defaults: "A card made by the release scripts has no `paircode=` in `cmdline.txt`, so the gate is on"
    (`building.md:29`).
  - Variants: `paircode=<8 digits>` = FIXED, and `paircode=0` = gate off, development only (`building.md:40-41`).
  - Headless units also get `/sidecar-paircode.txt` (`building.md:40`).
  - Five wrong codes lock that computer out for a minute (`web-ui.md:46`).
  - Revoke: FORGET DEVICES, `pair=revoke`, or delete `/.rytm/pair.txt` (`building.md:42`).
- **Tools:** `POST /pair` (`code, remember=1, name`) → `{token, client, secret}`, then `POST /pair/resume`
  (`client, secret`) → `token`. Send `X-Sidecar-Auth: <token>` as a header, "never in the URL (`?tok=` is refused)"
  (`building.md:38`).
- **Open endpoints:** "`/`, `/health`, `/status`, `/log` and the pairing endpoints. The serial console (`:sdf`) is
  never gated" (`building.md:39`). API adds `/pair/status`, `/pair/show` and `/bundle-sw.js` (`API:16`).
- **Gated:** everything else: `/cmd`, `/fs/*`, `/usb/*`, `/bundle/*`, `/wifi/*`, `/blackbox`, `/um`, `/time`,
  `/midibridge`. An unpaired call answers HTTP 200 or 401 with the header `X-Sidecar-Pair: required` (`API:17`).
- **Same-origin rule:**
  - `/cmd`: "A request whose Origin or Referer is another site is refused (400)" (`web-api.md:26`).
  - `/wifi/*` POSTs: "accepted only from the page itself (same origin)" (`web-api.md:51`).
  - `/fs/*` reads also need `-H "Origin: http://sidecar.local"` (`building.md:38`).
  - API notes 403 for not-same-origin (`API:15,293`).
  - A native macOS client must therefore send `Origin: http://sidecar.local`, or the IP form it pairs with. Pairing is
    per origin (`web-ui.md:22`).
- **Refused from `/cmd`:** `usbmidi=os:on` (`DOCS/RELEASE-NOTES.md:210`) and the watchdog test (`web-api.md:40`).
- Plain HTTP only, at most 4 connections, and a 5th gets `503 busy` (`web-api.md:8`).

## G. Card options (`CARD/cmdline.txt`, `CARD/config.txt`)

- `cmdline.txt:1` = `sdport=0 socmaxtemp=78`. That is all.
  - `sdport=0` "turns off writing boot files over the network. Leave it in" (`DOCS/INSTALL-PI.md:64`). So remote
    `sdboot.py install` is off.
  - `socmaxtemp=78` slows the CPU to 600 MHz at 78 °C (`D/getting-started/install-pi.md:107`).
  - With no `paircode=`, the **gate is on** with a new code every boot.
  - Every other option is at its default (`install-pi.md:91-109`): no `recbuf=` (auto = 256 MB on a Pi 4, `:105`),
    no `nvme=` (0), no `gadget=` (USB-C gadget on, Pi 5 `gadget=0` turns it off: `DOCS/KNOWN-ISSUES.md:116`), no
    `usbpowerdelay=`, no `usbmidi=`, `web=1`, `display=1`, and `ip=169.254.61.60` (`:97`).
- `config.txt` has nothing about storage, USB or Wi-Fi. It holds boot and display settings only: `arm_64bit=1`,
  `kernel_address=0x80000`, `[pi4] armstub8-rpi4.bin`, HDMI 800x480 (`:20-24`), `[pi5] kernel=kernel_2712.img`
  (`:28`), and the sdboot block `kernel=sdboot.img` / `initramfs engine.img` (`:50-56`).
- Wi-Fi state lives in `/.rytm/wifi.txt`, and pairing in `/.rytm/pair.txt` (both present on CARD, **contents not
  read: secrets**). Card-root `sidecar-wifi.txt` is imported at boot and then deleted (`DOCS/RELEASE-NOTES.md:480`).
  The blackbox shows the toggles: "wifi: stored on=0 in /.rytm/wifi.txt (the next boot)".
- CARD binaries (listed, not read): `engine.img` (5.1 MB), `sdboot.img`, `kernel_2712.img`, `armstub8-rpi4.bin`,
  `start4.elf`, `fixup4.dat`, `bcm2711-rpi-4-b.dtb`, `bcm2712-rpi-5-b.dtb`, `bcm2712d0-rpi-5-b.dtb`, `overlays/`, `firmware/`.

---

## Supported / Needs firmware / Unsupported (0.4.4, for the macOS app)

| Capability | Verdict | How / why |
|---|---|---|
| Storage dashboard: per-volume state, fs, total/free, link, model, why, pulls, exFAT flag, bench | **Supported** | poll `GET /status` (open) `stor`; `stor=free:<VOL>` when `freeMB` is null |
| Dashboard: per-volume stream budget | **Supported** | `/status.stream.vols` |
| Dashboard: unwritten RAM-store edits | **Supported (fields), semantics inferred** | `/status.store.unwritten/oldestMs/held` (undocumented) |
| Dashboard: recorder target and health, library | **Supported** | `/status.rec` (`vol`, `volOk`, `freeMB`, `drops`), `/status.library` |
| Dashboard: meaning of `busy` / `err` | **Needs firmware source reading** (not a change) | defined in `pi/engine/stor_pi.h`, not in the docs |
| Browse (`/fs/ls`), download (`/fs/get` ranges) | **Supported** (gated + Origin) | SD at `/`, drives at `/USB…` (`PAGE:2587`) |
| Upload, resumable + CRC (`/fs/put`) | **Supported** | `.part` then atomic move; `409 expected N` resumes |
| Recursive upload | **Supported (client-side)** | `/fs/mkdir?p=1` + `/fs/put` per file (the page's "Upload folder") |
| mkdir / rename | **Supported** | `/fs/mkdir[?p=1]`, `/fs/mv`; `/.rytm`, `/Samples`, `/Plugins` cannot be renamed; boot files read-only |
| Delete | **Supported: file or empty folder only** | `/fs/del`; recursive delete = client walks the tree (as the page does for takes, `PAGE:2890-2891`) |
| USB data-drive eject | **Supported** | `POST /usb/eject vol=USB` → `{ok,error}` (preferred: synchronous verdict), or `/cmd stor=eject:USB`; confirm via `stor.vols[].state=="ejected"` |
| Re-mount after eject without replug | **Supported on Pi 4** | `stor=rescan` (Pi 4), `stor=mount:<VOL>`; Pi 5 needs a replug |
| Eject refusal while busy / guard rails | **Needs firmware** for a documented guarantee | today: the app must gate on `rec.state`, `rec.vol`, bundle jobs and bench itself |
| SD-card eject | **Unsupported** | boot drive and place of record; the page hides it (`PAGE:1893`) |
| Safe shutdown / halt | **Needs firmware** (no command exists) | the design treats a power cut as safe; the app can only show "safe to unplug" when `store.unwritten==0`, `rec.state==0` and no bundle/bench job is running |
| Restart / reboot | **Needs firmware** | only side effects (`/wifi/join`, installs, watchdog); none is a clean restart primitive |
| Boot from USB / NVMe | **Unsupported** | SD is the boot drive and place of record (`storage.md:8,57`); the card must stay in |
| Samples played from a USB/NVMe drive | **Unsupported in 0.4.4** (budget plumbing exists) | `storage.md:14,104` |
| Bundle export to a USB stick | **Unsupported in 0.4.4** (disabled, hang at its end) | `projects-bundles.md:148` |
