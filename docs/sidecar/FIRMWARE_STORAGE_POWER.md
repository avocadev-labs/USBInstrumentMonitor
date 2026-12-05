# Sidecar firmware: storage, eject, power (read-only analysis)

- Repo: https://github.com/trigcondition/sidecar-firmware (GPL-2.0), cloned `--depth 50` to
  `/Users/avocadoshnitzel/Documents/Research/AnalogRytm/Firmware/trigcondition__sidecar-firmware`
- **Commit analysed:** `71f5f9e` = tag `v0.4.4` (merge of PR #35 "release-0.4.4"). Its tree is byte-identical to
  `05c4818 VERSION 0.4.4` (`git diff --stat 05c4818 HEAD` is empty), so both names give the same answers.
- Nothing built, run or flashed. No contact with the Pi.
- Paths below are relative to the repo root. `pi/engine/` is the Circle kernel and `core/` is the portable engine.

---

## 1. Storage volumes: `/status` → `"stor"`

**Where it is built**
- `pi/engine/stor_pi.cpp:463-473` `stor_pi::Status()` appends `,"stor":{` + `stor::json_vols()` + `,` + `storbench::json()` + `}`.
- `pi/engine/stor_vol.cpp:346-367` `stor::json_vols()` writes `"exfat":bool,"vols":[...]`.
- The state lives in `stor::Status s_St[kVols]` (`stor_vol.cpp:15`). The struct is at `stor_vol.h:43-56`.

**The volumes are a fixed array of 5, always in this order** (`stor_vol.h:15`, `stor_vol.cpp:9-12`):
`SD`, `USB`, `USB2`, `USB3`, `NVME`. The FatFs drives are `SD:` `USB:` `USB2:` `USB3:` `NVME:` and the Circle
devices are `emmc1` `umsd1..3` `nvme1`. A slot is assigned by Circle's `umsdN` numbering, not by the drive itself.

**Every field of `vols[]`** (`stor_vol.cpp:354-363`):

| JSON | source | meaning |
|---|---|---|
| `name` | `kName[v]` | "SD", "USB", "USB2", "USB3", "NVME" |
| `state` | `state_name(st.state)` | `absent` / `present` (seen but not mountable) / `mounted` / `ejected` / `unavailable` (NVME on Pi 4, or `nvme=1` not set) (`stor_vol.h:22-29`) |
| `fs` | `fs_name(st.fs)` | "", FAT12, FAT16, FAT32, exFAT (exFAT only in a `STOR_EXFAT=1` build; top-level `"exfat"` says which) |
| `totalMB` | `st.total >> 20` | from `(n_fatent-2)*csize*512` at mount (`stor_pi.cpp:72`) |
| `freeMB` | `st.free >> 20` or **`null`** | `null` when `free_known` is false: a FAT32 without valid FSINFO is not counted at mount. `stor=free:VOL` counts it (`stor_pi.cpp:76-83, 225-233`). The count is taken at mount and only updated by `stor=free:`, a bench, or for SD every 1 s / 10 s poll (`stor_pi.cpp:305-319`), so for USB it is **stale after writes** |
| `link` | `link_name(link, gen)` | "USB 3 SuperSpeed", "USB 2 HighSpeed", "SD HS 4-bit 50 MHz", "PCIe gen 2 x1" |
| `model` | `st.model` | **USB: `"vvvv:pppp"` VID:PID** from the device descriptor (`stor_pi.cpp:119-125`). **NVMe: the model string** (`PropertyProduct`, `stor_pi.cpp:99-107`). SD: "" |
| `why` | `st.why` | for `present`: what sector 0 shows, e.g. "GPT partition table: use the MBR scheme (FAT32)" (`stor_vol.cpp:263-311`). NVMe: "no SSD answered at boot" |
| `err` | `st.err` | **the last mount's FatFs `FRESULT`** (0 ok). Set only in `mount_new()`: `0` on success, `e` on failure (`stor_vol.cpp:39, 49`). Cleared by pull, eject or remount. It is not an I/O error counter |
| `busy` | `st.busy` | **only the storage bench**: `stor::set_busy(vol,true)` in `storbench::start` (`stor_bench.cpp:315`), false at its end or cancel (`stor_bench.cpp:70`). Nothing else calls `set_busy` |
| `pulls` | `st.pulls` | times the drive vanished from the tree **while mounted** (`stor_vol.cpp:145-152`). Survives a re-plug: `mounts`, `pulls` and `ejects` are carried over (`stor_vol.cpp:158-160, 186-188`) |
| `mountMs` | `st.mount_us/1000` | how long the mount and free count took |

**Not in the JSON:** `st.rec` (the recorder's hold, which blocks eject), `mounts`, `ejects`, `gone` and `gen`. To see
"recorder holds this drive" read `/status` → `"rec":{"state":N,"vol":"USB",...}` (`rec_pi.cpp:1029-1037`).
`state` is 0 idle, 1 armed, 2 recording, 3 finishing (`recorder.h:122`).

**Stable identifier:** no serial number is read. A USB drive gives only VID:PID, so two identical sticks look the
same. NVMe gives only the model string. The slot name (`USB`/`USB2`) depends on enumeration order. A companion app
can tell drives apart by `model` + `totalMB`, and if it must be unique, by a marker file it writes to the drive (but
`/fs` cannot write to drives; see §3).

`/usb/status` (bundleweb.cpp:~293-305) is a second, smaller view: the **mounted USB sticks only** as
`{"present","vols":[{"drive":"USB:","name","free","total","free_known"}],"job":"<drive of bundle job>"}`, with
sizes in bytes.

## 2. Eject

### Two entry points, one core function
- **Console `stor=eject:<VOL>[!]`** → `stor_pi::Command` (`stor_pi.cpp:421-441`). It works for any VOL including NVME.
  `!` cancels **only the bench** first (`stor_pi.cpp:435`). It does **not** know about bundle jobs: "The console's
  `stor=eject:USB` does not know the job: the job then fails at its next step as on a pull" (docs/BUNDLES.md:325).
  Over the web it goes through `POST /cmd c=stor=eject:USB`, and the reply is only `ok\n` (web.cpp:631-634). **The
  result appears only in the log** (`/log`) and in `/status`.
- **`POST /usb/eject [vol=USB:]`** → `bundleweb::handle` (bundleweb.cpp:307-313) → `core::bundle::eject(drive)`
  (core/bundle/bundle.cpp:586-594) → `env.vol_eject` = `bundle_pi::vol_eject` (bundle_pi.cpp:75-78) → `stor::eject(v)`.
  - It handles `USB:`, `USB2:` and `USB3:` only (`vol_index` scans kUSB..kUSB3), **not NVME**. With no `vol=` it
    picks the first mounted stick.
  - Bundle job on that drive: in phase `kCommit`/`kLink` it **refuses** ("busy: an import is finishing (a moment)").
    Otherwise, when the job is busy or in `kReady`/`kServe`, it **cancels** the job (`cancel()` → `cleanup_failed()`
    closes the files and unlinks `.part`, bundle.cpp:610-617, 664) and then ejects.
  - Reply: `{"ok":true,"msg":"safe to remove"}`, or `{"ok":false,"error":"<why>"}` with r.status 409. **The HTTP
    status is 200 in both cases** (web.cpp:865: "other refusals: HTTP 200 with {"ok":false,...}"), so check `ok`.
  - Gate: pairing token **and the strict same-origin check** (bundleweb.cpp:129-134 `post_ops` + `!from_page` → 403;
    `bPage = FromPage(..., TRUE)` at web.cpp:862). A native client must send `Host: sidecar.local` (or the IP) **and**
    `Origin: http://sidecar.local` (or a Referer) that names that host (wifi_conf.cpp:259-265).

### `stor::eject(v)` step by step (`stor_vol.cpp:173-198`)
1. SD → "the SD card is the boot card: it is never ejected".
2. unavailable → "not on this board". Already ejected → "already ejected: safe to remove" (an **error string**, so
   `/usb/eject` replies `ok:false`). Absent → "nothing to eject".
3. **`st.rec` → refuse**: "the recorder writes to it (armed or recording): rec=stop first". `!` does not override
   this. `rec` is true while recorder state != idle (armed, recording or finishing) and the destination is this
   volume (`rec_pi.cpp:545-553` `HoldDest`, run after every rec command and every loop pass).
4. **`st.busy` → refuse**: "in use (the bench: stor=cancel first, or add ! to cancel it)".
5. If mounted: `OpUnmount` = `f_mount(0, drive, 0)` (`stor_pi.cpp:88`). **There is no `f_sync` and no `CTRL_SYNC`
   here.** It relies on every user having already closed its files. Circle's USB mass storage writes synchronously
   (no device-side write cache in the driver: `stor_diskio.cpp` calls `pDevice->Write` directly), so closed files are
   on the medium. A FIL left open would just become invalid and its unwritten tail would be lost.
6. `OpEject` = `disk_ioctl(pdrv, CTRL_EJECT)` → `CDevice::RemoveDevice()` (`stor_diskio.cpp:308-329`). USB: the
   device leaves Circle's tree. NVMe: not supported, so it returns false.
7. **The state becomes `ejected` unconditionally** (`stor_vol.cpp:186-189`), and the function returns 0 (success)
   **even when `RemoveDevice` failed**. Then it only logs: "unmounted (the USB device did not detach: safe to remove)",
   or for NVMe "unmounted (the SSD stays attached until power-off; stor=mount:NVME mounts it again)".
   `f_mount(0,…)` returns nothing to check (`void OpUnmount`). **So a failed flush or unmount can never leave the state
   other than `ejected`.** The state flips synchronously, before the HTTP reply is written.

### Who blocks eject and who doesn't

| user | effect on eject |
|---|---|
| recorder (`rec.vol` = this drive, state armed/recording/finishing) | **refused**, both paths, `!` too |
| storage bench | **refused** (`busy`). Console `!` cancels it first; HTTP has no force |
| bundle export/import job on this stick | `/usb/eject`: **cancels** the job (waits only in kCommit/kLink). Console: **ignores** it, and the job fails on its next step via `vol_ok()` (bundle.cpp:625-629) |
| `/fs/get`, `/fs/ls`, `/fs/del` on `/USB/Recordings/...` | not tracked. Each call opens and closes within one request on core 0 (web.cpp:269-300), and eject also runs on core 0, so they cannot overlap |
| `/fs/put`, `mkdir`, `mv` | **never touch a drive**: refused with 403 "a drive's recordings: ... never written" (fsweb.cpp:233, 328, 340, 367) |
| sample streaming | **does not use drives** in 0.4.4. USB/NVMe are core-0-only and core 3 never touches them (stor_vol.h:7-9). The library indexes the card only (core/lib/library.h:22). `stream.vols` / `core/pool/stream_budget.h` is only a budget model fed by the bench |
| library | card only (same) |

### After eject
- `stor::mounted(v)` is false, so bundles (`vol_ok`), the recorder (`DestOk`, rec_pi.cpp:554) and the bench (`refuse`)
  all refuse the drive. **`/fs/*` has no explicit check.** `/USB/Recordings` paths are mapped to `USB:/...` and FatFs
  fails on its own (unregistered volume → `FR_NOT_ENABLED`), so the reply is a generic failure rather than a clear
  "ejected" message.
- **`stor=rescan`** (Pi 4 only): `CUSBHCIDevice::ReScanDevices()` (stor_pi.cpp:449-457). An ejected stick that is
  still plugged reappears. `poll()` sees `kEjected` with `gone` set and mounts it again (`stor_vol.cpp:163-166`). On
  the Pi 5 you have to unplug and replug.
- **Re-plug:** `kEjected`: when `!present` it sets `gone=true`. When a device later appears it calls `mount_new()`.
  `poll()` runs on UpdatePlugAndPlay changes and once a second (stor_pi.cpp:302-321).
- **`stor=mount:VOL`** → `mount_again()`: for an ejected or present drive, it sets the state to absent and the next
  poll mounts it (an NVMe after eject, a re-formatted stick).
- **`pulls`**: incremented when a mounted drive disappears without an eject (unmount happens after the fact). It
  never resets until reboot. A companion app can show it as a "pulled without eject" warning.

## 3. Code paths that open files on USB/NVMe, and locking

- Recorder: `rec_pi.cpp`. It writes takes to `<VOL>:/Recordings/<take>/`, from a RAM ring, one 64 KB piece per loop
  pass (kernel.cpp:2154). It is guarded by `stor::set_recording`.
- Bundles: `core/bundle/*` through `core::File` (pi/engine/platform_pi.cpp:42-65, drive-prefixed paths), stepped by
  `bundle_pi::poll` (kernel.cpp:2159). It is guarded only through `core::bundle::eject` cancel and `vol_ok`.
- `/fs/get|ls|del` on `/USB*/Recordings`, `/NVME/Recordings`: `web.cpp:206-321` (`BRead` opens a `core::File` per
  request for drives).
- Bench: `stor_pi.cpp:150-207`, guarded by `busy`.
- `rec=fix:VOL` / abandoned-take recovery: rec_pi.cpp:794-797.
- **There is no central open-file counter or volume lock.** There are two booleans: `busy` (bench) and `rec`
  (recorder). Everything else relies on "all of it runs on core 0, so it serialises" (stor_vol.h:7-9) and on
  `FF_FS_LOCK 0` (fsweb.h "busy" comment). FatFs's per-volume spin lock is deleted at unmount.

## 4. SD card unmount at runtime

**No.** `stor::eject(kSD)` always refuses (stor_vol.cpp:175) and `mount_again` says "SD is mounted at boot only".
The SD is the boot medium and carries the engine's whole state (`/.rytm`, settings, the RAM store's source, Wi-Fi
and pairing). Core 3 reads it continuously through the card queue (sample streams, `core/msamp/cardq.h`).
`Fs::begin()` mounts it once (platform_pi.cpp:615-617). The only other `f_mount(…"SD:")` calls are blackbox_pi.cpp:142/158,
for the test mode with the card not mounted.

## 5. Power: halt, reboot, shutdown

- `main.cpp:11-19`: `pKernel->Run(); halt(); return EXIT_HALT;`. `CKernel::Run` is `void` and an infinite `for (;;)`
  (kernel.cpp:2079-2091). **There is no `TShutdownMode`, `ShutdownHalt` or `ShutdownReboot` anywhere.** Returning
  from `Run` would reach `halt()` (Circle's: core 0 stops, the board stays powered).
- **The single reboot path is `CKernel::StopAndReboot(why, tryboot)`** (kernel.cpp:2043-2058):
  log → `crumb::Why` → `m_pTransport->Stop()` + `m_Usb.Stop()` → 50 ms → optional tryboot flag → `blackbox_pi::Flush()`
  → `m_Watchdog.Stop()` → Circle `reboot()`. **It does not drain the settings queue, stop the recorder, cancel
  bundles or unmount drives.**
- Its callers, polled each loop pass in kernel.cpp:2437-2443:
  - `s_bRebootRequested`: the flasher's magic on the UART.
  - `m_pSidecar->TakeReboot()`: a reboot SysEx on USB-C MIDI, `usbreboot=1` (reboot_sysex.h).
  - `g_Guard.FatalWhy()`: a render core missed its deadline.
  - **`m_pWifi->TakeReboot()`: Wi-Fi.** `CWifi::Join()` stores the config and sets `m_nRebootAt = uptime + 2`
    ("the answer goes out first", wifi.cpp:347-355). A failed trial's revert sets `+1` (wifi.cpp:641).
    `TakeReboot()` fires once uptime ≥ that (wifi.cpp:413-418). So `/wifi/join` → `CWifi::Join` → kernel loop →
    `StopAndReboot("the Wi-Fi settings ...")`.
  - **`bridge::take_restart()`: the device-profile restart.** core/device/device.cpp:125-148 → `hooks.device_restart`
    → bridge.cpp:113. **This is the only path that drains saves first** (see §6).
  - `CSdFiles::TakeReboot()`: **TCP 7310 `REBOOT` / `TRYBOOT`** (sdfiles.cpp:389-397). The port is gated by pairing
    `AUTH` (sdfiles.h:6-22). This is an existing, authenticated network reboot, but it is a hard one.
- Watchdog: `CBcmWatchdog` starts at 15 s in Run (kernel.cpp:2086, re-fed at 2106). A hang reboots. The console verb
  `wdtest` hangs core 0 on purpose (console.cpp; refused on `/cmd`, web.cpp:629).
- **No console verb for reboot, restart, halt, shutdown or poweroff.** The dispatch chain in `CConsole::Command`
  (console.cpp:160-200: wifi, rec, stor, bundle, pair, midibridge, lib, sdf, version, wdtest, link=, selftest=, then
  `CKernel::Core0Command` kernel.cpp:987ff, then the control-core queue) has none. A grep for
  `"reboot|"restart|"halt|"shutdown|"poweroff` in pi/engine and core finds nothing.
- Halt caveat: neither the Pi 4 nor the Pi 5 can cut its own power under Circle here. A "halt" would mean "CPUs stopped,
  watchdog off, safe to pull the plug". [inferred: Circle's `halt()` stops the calling core. Check whether cores 1-3 need
  `CMultiCoreSupport` IPI halt in Circle Step51.1.1 before relying on it.]

## 6. Persistence: what a power cut can lose

- **Settings files** (LFO per-kit, INSERT per-kit, fxin, keys, seq patterns and tracks.txt, project, the project
  index, juno/fm lists through `um.cpp:1046`): each module marks itself dirty and saves **about 1 s after the last
  change** (`lfo.h:93`, seq.cpp:48 `kSaveMs=1000`). It saves through `core::fmt::post_queue` / `write_atomic`
  (tmp → read back → rename, keeping `.prev`) into the card queue, which runs on core 3 in `core::idle_save()`
  (core/engine.cpp:119-170).
  - `/status` `"store":{files,bytes,ready,unwritten,oldestMs,held,heapFree}` (bridge.cpp:586-598).
    `unwritten` = cardq pending + fmt queued/slot writes. `oldestMs` = the oldest one's age. `held` = posted writes the
    card core has not taken after `kTakeBackUs`. **"An edit still inside its 1 s settle has not been posted yet and
    is not counted"** (bridge.cpp:587-588). So `unwritten==0` is necessary but not sufficient.
  - `store.files/bytes` is the RAM **read** cache of the project (core/store/store.h). It holds nothing that needs
    flushing.
- **Recorder ring:** RAM (`recbuf=` 64-256 MB) drained one 64 KB piece per loop. A cut leaves the take without final
  headers. Recovery uses the `.recording` marker plus directory size updates every 2 s and fixes the headers at the
  next mount (docs/STORAGE.md:78-86).
- **Blackbox:** core 0 appends `/.rytm/blackbox.log` when due. `blackbox_pi::Flush()` is called only by
  `StopAndReboot`.
- **Wi-Fi and pairing:** written at once (`CWifi::Store`, `paircode_pi::Save()`). Display settings: `m_bSaveDisplay` in
  the loop.
- **Song recording / journal**, project rename, prjslot copy: multi-step card jobs (`rename::moving()`,
  `prjslot::moving()`, `song::idle()`).
- **There is no single "flush everything now" function.** The closest is the device-profile restart's **`leaving` mode**:
  - `device::leaving()` (device.cpp:123) makes `idle_save()` call `lfo::save_due()`, `ins::settings_due()` and
    `seq::save_due()`, which **skip the 1 s settle** (engine.cpp:141-152).
  - `device::step(settled)` waits for `settled = !lfo::dirty() && !fx::card_dirty && !ins::settings_dirty() &&
    !seq::unsaved()` (engine.cpp:163-167).
  - Then it posts its own file **behind** everything in the FIFO queue and waits for `post_result == kPostOk`. Only
    then does it fire `hooks.device_restart` (device.cpp:131-143).
  - This is exactly the drain a `/power` needs, but today it is hard-wired to "change state folder" (`g_link.saving`).

## 7. HTTP server: registration and gating, and a design for `POST /power`

**How endpoints work:** there is a single `CWebServer::GetContent(pPath, pParams, pFormData, ...)` (web.cpp:479ff), a
long `if / else if (strcmp(pPath, ...))` chain on core 0's web task. There is no registration table.

Gates, in order:
1. `paircode_pi::WebOn()`: WEB UI off on the Rytm, so 503 for everything (web.cpp:489-501).
2. **The pairing gate:** any path **not** in `Open()`'s allow-list (`/`, `/index.html`, `/bundle-sw.js`, `/health`,
   `/status`, `/log`, `/pair*`, web.cpp:405-411) needs a token, `X-Sidecar-Auth` header or `tok=` in the POST body,
   checked by `paircode_pi::Gate().check(pTok)` (web.cpp:505-510). **A new path is gated by default.**
3. Per endpoint: **`FromPage(..., bStrict)`** (web.cpp:369-380). Strict (`same_origin`) needs Host ∈ {`<hostname>.local`, IP}
   and an Origin/Referer on that host. Lenient (`not_cross_site`) also lets a request with neither header pass (curl).
   `/wifi/join|forget|power`, `/midibridge/set` and the bundle POSTs use strict. `/cmd` and the `/fs` writes use
   lenient.
4. Replies are always HTTP 200 + JSON `{"ok":...}` (WifiReply web.cpp:449-463). Circle's error pages carry no body.

**Design: `POST /power` with `action=halt|reboot`** (+ `rec=stop` to confirm stopping an active take)

- **Where:** a new branch in `web.cpp` `GetContent`, next to `/wifi/` (web.cpp:778). It is **not** added to `Open()`, so
  pairing is required. Use **`FromPage(..., TRUE)` strict**, like `/wifi/join`. A native macOS client must then send
  `Host: sidecar.local` + `Origin: http://sidecar.local`. If that is unwanted, use lenient for this path only; the
  pairing token is still required. Parse `action` and `rec` from **the body only** (`FormValue(pFormData, ...)`),
  never the query string, like wifi.
- **Logic:** a new `pi/engine/power_pi.{h,cpp}` (core 0), modelled on `CWifi::TakeReboot`:
  `const char *power_pi::Request(kind, bStopRec)` returns null or a refusal string, `power_pi::Step()` is called from
  the kernel loop, `int power_pi::Take()` returns none/reboot/halt, and `power_pi::Status(CString*)` adds
  `,"shutdown":{"phase":..,"waiting":..,"error":..}` to `/status`. Do not use `"power"`: it is already the supply's
  member (kernel.cpp:1846).
- **`Request` refuses synchronously** (reply `{"ok":false,"code":409,"error":...}`) when:
  - a request is already pending, or `CWifi` has `m_nRebootAt` set ("busy: Sidecar is restarting", wifi.cpp:309);
  - the recorder is armed or recording and `rec=stop` was not given ("the recorder is recording: send rec=stop to end
    the take first");
  - a song is recording or saving (`bundle_pi`'s `song_recording()`), or a project rename / prjslot copy is moving;
  - a bundle job is in `kCommit`/`kLink` (the same rule as `core::bundle::eject`), or an SD-file PUT is in progress.
  - Otherwise it returns `{"ok":true,"phase":"draining"}` at once. The client then polls `/status` → `shutdown`.
- **`Step()` sequence, using existing functions only:**
  1. **Block new jobs:** set a `power_pi::Leaving()` flag that `rec_pi::Command` (arm/start), `stor_pi::Command`
     (bench), `bundle` start and the `fsweb` writes check. These are about four one-line guards.
  2. **Recorder:** if active and confirmed, `g_Rec.stop()` (recorder.cpp:220). Wait until `rec_pi::UiState()==0`
     (state idle, so the ring is drained and the headers are written by `rec_pi::Poll`). Timeout about 10 s, then report
     `waiting:"REC"`.
  3. **Bench:** `storbench::cancel()`. **Bundle job:** `core::bundle::cancel()` (bundle.cpp:610). **Upload:**
     `FileClose()` (web.cpp:217, static in the same file).
  4. **Flush settings:** set the core side into leaving mode. Add a `core::device::flush_and(kind)` (or a separate
     `core::power` flag OR-ed into `device::leaving()`) that reuses device.cpp:125-148: `*_due()`, wait for `settled`,
     post a marker write (for example `/.rytm/shutdown` with the reason) and wait for its `kPostOk`. Because the queue
     is FIFO, everything posted before it is on the card. Then raise `hooks.power_done`. Also require
     `bridge store unwritten == 0 && held == 0` (bridge.cpp:590-596). Timeout about 15 s; on timeout report and abort,
     or proceed if the client asked to force.
  5. **Volumes:** for v in USB..NVME, if `stor::mounted(v)`, `stor::eject(v)` (stor_vol.cpp:173). This is safe now
     that rec and busy are clear. On Pi 4 the drives leave the tree; NVMe only unmounts.
  6. `Take()` gives the kernel loop (kernel.cpp:2437-2443) `reboot`: `StopAndReboot("asked on POST /power")`.
     For `halt`: a new `StopAndHalt()` that shares StopAndReboot's body (transport stop, `blackbox_pi::Flush()`,
     **`m_Watchdog.Stop()`**, or the watchdog reboots the halted Pi 15 s later) and ends in `halt()` instead of
     `reboot()`. Show "SAFE TO UNPLUG" on the display first (`m_pDisplay`), because halt cannot cut power.
- `bridge::take_restart` → `StopAndReboot` already proves the "drain then reboot" handoff from core 3 to core 0 works.
  `/power` would make that path general.

## 8. Build

- **Toolchain:** Docker image `rytm-circle` (pi/circle/Dockerfile): `debian:bookworm-slim` + **Arm GNU Toolchain
  13.3.rel1 `aarch64-none-elf`**, downloaded as the **`aarch64-aarch64-none-elf`** archive, which is the
  *aarch64-Linux-hosted* build. **Circle tag `Step51.1.1`** (`pi/circle/build.sh:10`, cloned from rsta2/circle), with
  about 30 Circle patches applied in pi/engine/build.sh (gadget, xhci, http-auth/origin/case, mdns, fatfs-expand, ...).
  Circle is configured with `./configure -f -r $R -p aarch64-none-elf- --multicore --kernel-max-size 16`
  (pi/engine/build.sh:106). Wi-Fi needs Circle's addon/wlan hostap submodule (rsta2/hostap).
- **Steps:** `pi/circle/build.sh` (Circle checkout + base build) → `pi/engine/build.sh` (`RASPPI=4|5`, options
  `PI5_GADGET`, `STOR_EXFAT`, ...). Output: `kernel8-rpi4.img` / `kernel_2712.img`. `make-sd*.sh` / `flash.sh` deploy;
  **do not run those**.
- **macOS arm64:** feasible, and in fact the natural host. The README says the scripts "were written on macOS" (BSD
  `sed -i ''`), and the Dockerfile's toolchain is the aarch64-hosted one, so it runs natively in an arm64 Linux
  container (Docker Desktop / colima / OrbStack) on Apple Silicon. An x86 host would need emulation instead.
  `core/` also builds and tests natively on macOS without a cross compiler (`make -C core engines && make -C core test`,
  `tools/run_portable_tests.sh`). Not attempted here.
