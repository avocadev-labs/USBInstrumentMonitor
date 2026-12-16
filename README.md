# USB Instrument Monitor (Deluge · Octatrack · Analog Rytm)

> **Quick start.** `./build.sh`, then `/private/tmp/DelugeUSBMonitor-mixer --self-test` (no hardware needed), then
> `./package_apps.sh` to install Octatrack.app, Rytm.app and DLG.app into /Applications. Requires macOS 13+, Command Line Tools
> (`swiftc`), the "USB Instrument Monitor Dev" signing identity and the Octatrack Slicer repo (its exporter is compiled in).
> `main` is the v63 baseline; newer work lives on feature branches (see CLAUDE.md).


Menu-bar app: monitors each machine's USB audio on the Mac, sends MIDI transport, and clocks the machine.
Since 2026-10-31 it ships as three apps built from one binary by `package_apps.sh`: `/Applications/Octatrack.app`
(OCT, bundle `local.monitor.octa`), `/Applications/Rytm.app` (RYTM, bundle `local.monitor.rytm`), both with the Elektron-logo
icon, and `/Applications/DLG.app` (Deluge, bundle `local.monitor.dlg`, pixel-logo icon). Info.plist `MonitorMachines`
(`deluge`/`octa`/`rytm`) picks the status items; without it all three show (e.g. running the bare build). The combined
`Elektron.app` (`local.monitor.elektron`, 2026-10-29 to 10-31) and the older `USB Instrument Monitor.app` are retired. The
three apps no longer open at login (Dor, 2026-12-14): the login agent `local.deluge.usbmonitor.login`, which opened Octatrack,
Rytm and DLG, is switched off and kept as `~/Library/LaunchAgents/local.deluge.usbmonitor.login.plist.disabled`; rename it
back to `.plist` to restore it.

**Open on connect.** Each app opens when its own machine is plugged in (also at login when it is already plugged in), and
not otherwise. At launch the app writes `~/Library/LaunchAgents/<bundle id>.onconnect.plist` (`MonitorOpenOnConnect.swift`):
launchd starts the app's binary with `--device-connected` on a USB match, and that process opens the app and exits. The
USB numbers are each machine's `usbDevices` (`*Machine.swift`): Deluge `16d0:0ce2`, Analog Rytm MKII `1935:0b48`, Octatrack
`1935:0002`, read from CoreMIDI's remembered devices; a machine that shows other numbers in another USB mode needs them
added there. The agent follows the app when it is moved. Off for one app: `defaults write <bundle id> openOnConnectOff
-bool true`, then open the app once. Quitting an app while its machine stays plugged in keeps it closed until the next plug-in.

## Files

| File | Job |
|---|---|
| `Monitor.swift` | per-machine panel (`LaneControls`), audio lane, `MachineTransport` (CoreMIDI in/out), the `Monitor` app delegate (status items) |
| `MonitorMain.swift` | the app entry (copied to `main.swift` by `build.sh`): `--self-test`, `--render-rytm`, `--render-deluge`, `--keyboard-*`, else `NSApplication.run` |
| `MonitorHost.swift` | `MonitorHost` (where settings and `Fonts/` come from, `isPlugin`, the `midiOut` mirror) and `monitorDefaults`, used instead of `UserDefaults.standard` so the same sources also run inside the Avocado Rytm plug-in (`~/github/AvocadoRytm`) |
| `OctaBAMDetector.swift` | CoreAudio check for the OctaBAM USB audio device + device-list listener; gates the Octatrack AUDIO tab |
| `MIDIClock.swift` | `MIDIClockGenerator`: continuous 24 PPQN clock, host-time-stamped 100 ms ahead on a user-interactive thread; `MIDIClockRegistry`: one generator per destination |
| `RytmMixer.swift` | `RytmMixerLink`: Rytm MIDI link (sysex global/kit/settings reads and verified writes, mutes, levels) |
| `RytmMixerPanel.swift` | RYTM › MIXER view: Computer / Machine modes, responsive strip layout, WINDOW = own resizable window |
| `RytmMixerStrip.swift` | Mixer strip, `RytmFader` (long-throw fader), `RytmMeter` (segmented LED meter) |
| `RytmPerformance.swift` | `RytmPerformanceMode` ECO / BALANCED / FULL (`rytmPerformanceMode`), `RytmRenderBudget` (rates per UI channel), `RytmUIClock` (the one clock behind every periodic Rytm redraw: display link or timer, suspended while the panel is off screen), `RytmPerformanceBench` + Mach CPU / footprint probe |
| `RytmPerformanceSwitch.swift` | SETTINGS → PERFORMANCE row: `RytmPerformanceSwitch` (three LED keys, leaf on ECO), `RytmEcoLeafView` by the title, `RYTM_PERF_BENCH` measuring hook; self-test |
| `RytmDriveProtocol.swift` | Elektron transfer SysEx (product 0x10): packing, list / read replies, sample-file header; self-test |
| `RytmDriveLink.swift` | Read-only +Drive client: slot names, folder listing, sample download → WAV cache |
| `RytmSnapshots.swift` | `--render-rytm <folder>`: offscreen PNGs of MIXER, SOUND (`smpl-*`, incl. `smpl-trig-*`) and the PADS LEDs in every mode state (`pads-*.png`; no MIDI / audio) |
| `HardwareKeyStyle.swift` | **every visual value of the keys and pads** (RYTM_BUTTONS.md): `HardwareKeyFamily`, `HardwareKeyState`, `HardwareKeyLook`, `HardwarePadLook`, transport LED colours, `LEDLevel` |
| `HardwareKeys.swift` | the key components: `drawLEDKeyBody` / `drawLEDLegend`, `HardwareKeyCell` (was `OctaKeyCell`), `HardwareTapKeyCell`, `HardwareKeySegments`, `setOctaLit`, and the one factory `hardwareKey` / `styleHardwareKey`; self-test |
| `PanelStyle.swift`, `PanelControls.swift` | shared panel look: pixel font, `PanelMetrics`, key lights, `PanelCheckCell`, `PanelView`; shared key/title/transport layout |
| `OctaStyle.swift` | Octatrack grid geometry (`OctaMetrics`, `octaGridLayout`) |
| `Fonts/` | Elektron Pixel Font by savingaurora (CC BY-SA 3.0) + its licence and readme; must ship together in `Contents/Resources/Fonts` |
| `Buttons/` | Analog Rytm MKII button sprites (user's asset pack, 256 × 256 RGBA PNGs + its README): transport `play/stop/record_{idle,pressed,active}`, blank `pad_01_{idle,pressed}` (all 12 pad sprites in the pack are byte-identical), `encoder_idle`; shipped as `Contents/Resources/Buttons`, loaded by `RytmButtonArt.swift` (see *Rytm button sprites*) |
| `RytmButtonArt.swift` | `RytmButtonArt`: loads a sprite family once, derives the active-ring and printed-symbol masks, draws keys (`drawKey`), the encoder (`drawEncoder`) and maps the pad body / face geometry; `rytmButtonArtSelfTest` |
| `OctaPanel.swift` | Octatrack panel (`extension LaneControls`) + shared `adoptHardwareLook` / `layoutMachineControls` (clock, transport, footer) used by the Rytm too |
| `RytmPanel.swift` | Rytm panel (`extension LaneControls`): `RytmPad` grey pads, `rytmPadLayout`, pad MIDI + flash, Monitor column |
| `RytmRecorder.swift` | Recorder engine: `rytmRecorderTracks` (Overbridge channel map), take naming, `RytmTakeWriter` (24-bit WAV stems), `RytmRecorder` (own capture of the Rytm device, meters, dropout padding) |
| `RytmRecorderWindow.swift` | "Analog Rytm Recorder" window opened by the Rytm panel's RECORDER key: arm keys, `RytmLevelMeter`, transport |
| `DelugeSong.swift` | `DelugeSongLink`: polls the Deluge's `song` sysex report; route decoding; shared `SysExAssembler` / `sendMIDIBytes` |
| `DelugeStyle.swift` | Deluge look: palette, `DelugeLogo` (firmware pixel logo → SVG / `DelugeLogoView` / menu-bar image), `DelugePadCell` cream pads, `DelugeLamp` LEDs, read-only `DelugeRoutingMatrix` |
| `DelugePanel.swift` | Deluge panel (`extension LaneControls`, `DelugeChrome`): layout, Main Mix readout, monitor pads, `delugeDiagnosis`, `macDefaultOutput` |
| `DelugeInstrument.swift` | `DelugeFollowLink` (notes/CCs on Follow channel A, default 15, `delugeFollowChannel`; every incoming CC with its channel; sysex replies) and the KIT section (16 row pads = notes 36–51, kit knobs); `--render-deluge <folder>` |
| `DelugeSynthPage.swift` | SYNTH page: big PLAY (MIDI Start/Stop, lit only from the Deluge's own Start/Stop), two stacked knobs + 5 pairs (`delugeSynthPair`), 2-octave `DelugeKeyboard`, TARGET readout; knob values kept as sent vs reported (`DelugeParamValues`), feedback bursts = clip/preset change; PREV/NEXT and SONG/CLIP/AFFECT ENTIRE disabled (no firmware path) |
| `DelugeScreenMirror.swift` | The Deluge's OLED over USB MIDI (HID sysex `F0 00 21 7B 01 02 00 01 F7` → 768-byte RLE frame), polled at 5 Hz only while the SYNTH page is on screen; `DelugeScreenView` draws its pixels, STALE after 1.5 s |
| `DelugeDevice.swift` | Which Deluge answers: "Deluge Port 1" chosen by name (Follow notes/CCs/feedback; port 3 never sends channel messages), Identity Request → firmware release (1.3.0, no build hash), sysex ping every 5 s → `DelugeLinkState` absent / silent / online; `DelugeRepeatFilter` drops a repeated CC value within 250 ms. Pings start only from the live panel (`DelugeFollowLink.start`), never in `--self-test` |
| `DelugeFollowParams.swift` | All 81 MIDI Follow parameters (`<cc_mappings>` tag, default CC, group), equal to the connected Deluge's card file on 2026-11-04; the SYNTH and KIT knobs take their CCs from it |
| `DelugeCardFiles.swift` | The Deluge's SD card over USB (stock JSON sysex): queued `dir` (25-entry pages), whole-file read, write (7-bit 512-byte blocks), seq 8–15. Card in a Mac reader → every request answers err 1 |
| `DelugeFollowSetup.swift` | ENABLE MIDI FOLLOW: edits the card's `SETTINGS/MIDIFollow.XML` (channel A = the app's channel, feedback A, param popup on; nothing else touched), saves the old file as `MIDIFollow-before-DLG.XML`, writes it with the stock JSON `open write:1` / `write` (7-bit blocks) / `close`. The Deluge reads it only at power-on, so the user switches it off and on. SELECT KIT ROW is in flash and stays a menu setting |
| `DelugeParamsWindow.swift` | "Deluge Params" window (PARAMS key on SYNTH and KIT): all 81 Follow params as knobs in 11 group tabs, solid arc = Deluge feedback, dashed = sent only; Follow status + ENABLE MIDI FOLLOW |
| `DelugePreset.swift` | Synth preset edited in place (XMLDocument): field table with firmware option strings and ranges, firmware value scaling (0–50, pan ±25, cables ±50), child element wins over attribute, every copy written, unmodelled data kept; official 2.x multi-root files keep the text beside `<sound>` byte for byte |
| `DelugePresetWindow.swift` | "Deluge Preset" window (PRESET key on SYNTH): open from the card over USB or a Mac file, 9 sections (SOUND … MOD CABLES), save as a new "… DLG.XML" next to the original, never over it; load it on the Deluge |
| `DelugeCommands.swift` | MIDI page: the stock learnable global commands (RESTART, PLAY, RECORD, TAP, LOOP, LAYER, UNDO, REDO, FILL, NEXT SONG, SHIFT) as keys, one note each on ch 16 (C-1 up), FILL / SHIFT held. Learned once on the Deluge (SETTINGS › MIDI › COMMANDS, stored in flash); TRANSPOSE left out (whole channel) |
| `DelugeFollowConfig.swift` | Reads `/SETTINGS/MIDIFollow.XML` from the Deluge's card (stock JSON `open`/`read`/`close`): channel A, track channels, feedback mode, CC map; the SYNTH page adopts the Deluge's channel A |
| `OctaCardModel.swift` | Card arranger rules: WAV/AIFF header, 44.1k/16-24 bit check, BPM names, FAT-safe names, project `[SAMPLE]` PATH parse/rewrite, `octaCardSelfTest` |
| `OctaCardStore.swift` | Card I/O: scan set (samples, slot usage, missing slot samples), move/rename (+ .ot, mirror, project repoint, backups), delete (refused if used), mkdir, empty-folder removal, copy into an AUDIO folder (+ .ot, mirror, no slot changes), send via octa_send.py, `_card_arranger_log.csv` |
| `OctaCardShortcuts.swift` | Card window shortcut table (`octaCardCommandGroups`): one list drives the ⌘ keys (matched by key code, so the Hebrew layout works), the lists' right-click menu and the key tooltips; `OctaCardKeyWindow` dispatches ⌘ keys only when the command validates, else AppKit gets them (text fields keep ⌘A/⌘⌫) |
| `OctaCardCommands.swift` | Card window keyboard: list keys (Space play, ←/→/Return folders, Esc clear filter), validation (read-only card, typing, selection), ⌘C/⌘V/⌘I/⌘O, folder delete, undo for rename/move/new folder/paste on its own `fileUndo` (the filter uses `textUndo`) |
| `Tests/OctaCardKeysSelfTest.swift` | temp-folder fixture: copy/folder removal on card + mirror, then the window's keys driven offscreen read-only |
| `OctaSamplerModel.swift` | SAMPLER tab rules: grid / transient slicing, chain move / duplicate / remove, 64-slice parts + free names, chain render (bit-exact or converted to 44.1k), read-back verification, card state, `octaSamplerSelfTest` |
| `OctaSamplerAudio.swift` | SAMPLER I/O: decode (WAV via the Slicer reader, others via AVAudioFile), source cache, audition player, card probe, `octaWriteChain`, `octaSendChain` |
| `OctaSliceEdit.swift` | Avocado-style slice edits for the SAMPLER waveform: hover 1–9 = N equal slices from the mouse, ⌥-click cut / merge, marker drag, 64 cap; FILE TO OCTA sends one file (waits for MICROCTA if unmounted); self-test |
| `OctaSamplerViews.swift`, `OctaSamplerWorkspace.swift` | waveform + slice chain strip; the SAMPLER page controller (`LaneControls.octaSampler`) |
| `Tests/run_sampler_export_test.sh` | real-file export test: 7 library files in mixed formats → chain → WAV + .ot, checked with the Slicer's `otcheck` |
| `OctaCardTable.swift`, `OctaCardWindow.swift` | "Octatrack Card" window + `showOctaCard()`; CARD key on the Remote, right-click > Octatrack Card…; `OctaCardTableView` = list with key/select-all hooks and right-click selection |
| `OctaRemoteModel.swift` | Octatrack Remote logic: page CCs, pattern = CC 0 + PC, TRACKS notes, channels / auto fallback, feedback parser + state, `octaRemoteSelfTest` |
| `OctaRemoteLink.swift` | Octatrack Remote's own CoreMIDI client on the PORT choice (send + feedback in, clock lamp, sent log) |
| `OctaMIDIPorts.swift` | Octatrack port choice (AUTO USB / picked DIN / Offline), shared by the remote and the panel's transport + clock |
| `Tests/OctaMIDILoopbackTest.swift` | `--octa-loopback-test`: the remote link through two virtual CoreMIDI ports |
| `OctaRemoteViews.swift` | `OctaRemoteKnob` (drag / scroll, ⇧ fine, ⌥-click centre), `OctaRemoteFader`, `OctaRemoteScreen` LCD |
| `OctaRemoteSurface.swift` | `OctaRemoteSurface`: the Octatrack Remote as the panel's REMOTE tab (built on first show); right-click > Octatrack Remote… opens that tab |
| `ElektronLogo.swift`, `DelugeLogo.swift` | the Elektron and Deluge brand marks; the Deluge mark is shared by the menu bar and `Tools/make_app_icons.swift` |
| `MachineBadge.swift` | the round AR / OT knob (letters + indicator dot): menu-bar template for Rytm / Octatrack and, via `letterPath`, the Overbridge-style app icons in `Tools/make_app_icons.swift` |
| `Tools/compare_renders.swift` | diffs two `--render-rytm` folders pixel-wise, tolerant of the random panel grain; the regression check for look changes |
| `RYTM_BUTTONS.md` | button audit (2026-11-01), the hardware key system, how to change a look, recovery, the design-pass plan |
| `package_apps.sh` | icons + Info.plist + copy + sign + relaunch for Octatrack.app, Rytm.app and DLG.app |
| `SDK/`, `RytmBridge.h` | libanalogrytm C structures used by the mixer |
| `build.sh` | builds `/private/tmp/DelugeUSBMonitor-mixer`; also compiles the Octatrack Slicer exporter from `~/Music/Music Production/Hardware/Octatrack Slicer/Sources/Core` (needs that repo) |

## Commands

```sh
./build.sh                                            # build (`devices(for:)` deprecation warnings are expected)
/private/tmp/DelugeUSBMonitor-mixer --self-test       # 46 PASS lines (hardware keys 2026-11-01), no hardware MIDI sent
/private/tmp/DelugeUSBMonitor-mixer --render-rytm /tmp/r-after            # PNGs of every Rytm view, both finishes
xcrun swiftc -O Tools/compare_renders.swift -o /tmp/compare_renders && /tmp/compare_renders /tmp/r-before /tmp/r-after   # exit 1 = a look changed
./package_apps.sh                                     # install + relaunch Octatrack.app, Rytm.app and DLG.app
Tests/run_sampler_export_test.sh                      # SAMPLER export on real files + otcheck (temp folder only)
```

Bump `CFBundleVersion` in `Info.plist` with every install.

**Avocado Rytm plug-in (2026-10-31).** `~/github/AvocadoRytm` compiles every `*.swift` here except `MonitorMain.swift` into
`libAvocadoRytmUI.dylib` and hosts the Rytm panel in a JUCE VST3 / AU / Standalone for Ableton Live. Keep this folder
building on its own (`./build.sh`, self-test) and host-neutral: use `monitorDefaults`, `MonitorHost.resourceBundle` and
`MonitorHost.isPlugin` rather than `UserDefaults.standard`, `Bundle.main` or app-only assumptions in panel code. Inside the
plug-in the settings domain is `local.monitor.rytm` (shared with Rytm.app), Auto CUE is never forced on, and
`sendMIDIBytes` mirrors channel-voice messages to the host.

**Signing.** Always sign with the identity **USB Instrument Monitor Dev**, never ad hoc: the microphone permission is keyed to
the signing certificate, and an ad-hoc signature changes with every build and re-prompts. The identity lives in its own keychain
`~/Library/Keychains/usbmon-sign.keychain-db` (password `usbmon-sign`, a throwaway self-signed key, created 2026-10-25) because the
login keychain's password no longer matches the Mac password. If codesign ever asks for a keychain password, run
`security unlock-keychain -p usbmon-sign ~/Library/Keychains/usbmon-sign.keychain-db` first.
If the bundle ever reports "a sealed resource is missing", delete `Contents/_CodeSignature` and re-sign.

## Octatrack OctaBAM detection (v79, 2026-10-31)

`OctaBAMDetector.swift`. A stock Octatrack MKII and an OctaBAM one both enumerate on USB as "Elektron Octatrack DPS-1"
(MIDI + card mode), so neither the USB name nor the MIDI port proves USB audio. Only OctaBAM publishes a CoreAudio device,
so AUDIO is available only when CoreAudio lists a **live, USB-transport device with input channels whose name/model names
the Octatrack and Elektron** (manufacturer string or vendor `:1935:` in the model UID). Aggregates (e.g. UCX2 Live) and
virtual devices never count. The monitor binds that device by its CoreAudio UID, not by a name match.

- Unavailable: AUDIO key disabled and dimmed (tooltip "OctaBAM USB Audio Required"), every routing / T1–T8 / mode key
  disabled, header `NO USB AUDIO`; a saved AUDIO page shows MIDI without overwriting `octaPage`. MIDI and SAMPLER unchanged.
- Live updates: a CoreAudio device-list listener (debounced 0.4 s), plus the 2 s Auto CUE timer as a fallback. Unplug stops
  the monitor without pausing Auto CUE; replug restores `octaChoice` / T8 / CUE modes, which are only written on clicks.
- A full-speed enumeration (2 ch) still counts as OctaBAM; the header shows `OCTABAM 2CH` (replug for 20).

## Octatrack SAMPLER tab (v56)

Third header tab next to AUDIO / MIDI (`octaPage` 0 / 1 / 2; the panel grows to 780 pt on this page). Built on first use.
- **Browser**: SAMPLE LIBRARY, OCTA CARD AUDIO (Mac copy while unmounted), EXPORTED CHAINS, or a chosen folder; search = every word
  in the path. Selecting a file decodes it (cache of 12) and, with AUDITION lit, plays it. Double-click a file = whole file into the chain.
- **Slicing**: FILE (one slice), GRID (− / + count), AUTO (Slicer onset detector, − / + sensitivity), .OT (the file's own sidecar).
  Click a slice = select + play, Shift = range, ⌘ = toggle, double-click or ADD = append to the chain.
- **Slice chain**: blocks show position, source, slice number, mini waveform, length, ▶ and ×; drag reorders the selection,
  Delete / ⌘D / ⌘A, DUP, REMOVE, CLEAR (second press or ⌥-click). Saved in UserDefaults `octaSamplerChain`; browsing never changes it.
  PLAY CHAIN renders exactly what will export and lights each block as it plays.
- **Export**: one WAV + .ot per 64 slices through the Octatrack Slicer's `OctatrackExport` (compiled in, not copied). Output is
  44.1 kHz PCM, stereo if any slice is stereo, 16-bit only if every source is 16-bit; 44.1k sources in that format are copied bit-exact,
  others resampled to the length `Resampler.mapFrame` gives. Every pair is read back and checked (format, length, .ot checksum + rules,
  every slice boundary) before it counts. Names never overwrite: `NAME`, then `NAME_2`…; >64 slices = first press offers the split,
  second press writes `NAME_01`, `NAME_02`…
- **Status / SEND TO OCTA**: MIDI lamp = the panel's MIDI port detection, USB AUDIO = the octabam device, CARD = file system only
  (`/Volumes/MICROCTA` is a volume, `SET_DORCULA_MAIN/AUDIO` exists, lists, writable). SEND is enabled only when CARD READY: renders +
  verifies in a temp folder, `OctaCardStore.sendPair` copies WAV then .ot to `AUDIO/CHAINS` (refuses existing names, removes a
  half-copied pair, mirrors to the Mac copy, logs to `_card_arranger_log.csv`), then verifies the card copies. octa_send.py is not
  used (its one-shot .ot would drop the slices). Sample slots are never read or assigned.
- **Not yet hardware-tested**: loading a chain on the Octatrack (slice playback, boundaries by ear), SEND on the real card, the
  Removable Volumes permission prompt.

## Octatrack Card arranger (v53)

Browses MICROCTA/SET_DORCULA_MAIN (Mac mirror `Octatrack Backup CARD/SET_DORCULA_MAIN`, read-only, while the card is not
mounted). Folders = AUDIO tree + project folders; columns NAME / LENGTH / FORMAT / OT (OK, rate, or reason) / BPM / USED.
PLAY (double-click) auditions, ADD… or drop Finder files = octa_send.py, drag rows onto a folder or MOVE = move, RENAME, NEW DIR,
DELETE (refused while a project slot loads it; Mac copy → `_removed from card <date>`), FINDER, RESCAN (also on mount/unmount).
Move/rename rewrites the PATH lines of every `project.work` + `project.strd` (card and mirror) after copying them to
`_card_arranger_backups/<stamp>/`; every action → `_card_arranger_log.csv`. A selected project folder lists its MISSING slot samples.
Snapshot 2026-10-24: 16 slot references point at samples that are not on the card (PROJECT 260807 ×6, 260730, Opal Template).

## Octatrack Remote (v51)

Since 2026-11-03 it is the fourth Octatrack tab (AUDIO | MIDI | SAMPLER | REMOTE, `octaPage` 3), no longer a window; its own
PLAY / STOP keys are gone because the panel's transport row sits right under it.
MKII-style control surface over stock 1.40C MIDI (no firmware module). T1–T8 select the track (⌥-click = mute), SRC/AMP/LFO/FX1/FX2
pick the page, LEVEL (CC 46) + knobs A–F (CC 16–45) go to the track's TRIG CHANNEL, crossfader CC 48 and scenes CC 55/56 go to the
AUTO channel. Trig modes: TRACKS (notes 24–31 play, 36–43 sample), PTN (CC 0 + PC on the auto channel), BANK, MUTE (CC 49), SCN A/B.
SYNC = CC 61 value 0 on every channel. AUTO CH = everything on the auto channel (projects whose TRIG CHANNELs are OFF).
UserDefaults: `octaRemoteTrackChannels` [8 Int, 0 = OFF], `octaRemoteAutoChannel` (10), `octaRemoteAutoOnly`, `octaRemoteSceneOffset`
(0; scene 1 = value 0 or 1 is unverified). Unit setup: CHANNELS T1–T8 = 1–8, AUDIO CC IN on, AUDIO CC OUT INT+EXT (else no knob
feedback), PROG CH RECEIVE on. Probe 2026-10-29: CC 61 got only `B0 3D 00` back = CC OUT still INT.

**Ports and sync (2026-11-05, branch octa-midi-audit; audit + test plan in `docs/OCTATRACK_MIDI_AUDIT.md`).**
PORT key: MIDI IN / OUT each AUTO (OctaBAM USB "Elektron Octatrack DPS-1") or any port picked by CoreMIDI unique ID (a DIN
interface; an absent picked port resolves to none, never to USB), Offline (sends nothing, keeps listening), PROG CH SEND channel
(incoming pattern reports; AUTO = lowest track channel, per manual 8.7.2) and the scene-1 value. `OctaMIDIPorts.swift` holds the
choice; the panel's transport/clock (`MachineTransport(endpoints:)`) follows it, so remote and clock never split across ports.
MON key = last 64 messages in/out on the LCD; IN / OUT / CLK lamps in the footer. Dashed knob arc = value the remote sent that the
unit has not reported (`OctaRemoteState.confirmed`); unit messages for a value sent < 250 ms ago are ignored (echo guard).
`--octa-loopback-test` drives the real link through two virtual "AvoLoop" ports (never the unit).
UserDefaults: `octaMIDISource`, `octaMIDIDestination` (unique IDs, absent = AUTO), `octaMIDIOffline`, `octaRemoteProgramSendChannel` (0 = AUTO).

## Behaviour (v39)

- **Analog Rytm Recorder** (v52, 2026-10-29): RECORDER key (left of MIXER) on the Rytm panel opens its own window; `--show-recorder`
  opens it at launch. Tracks = Overbridge's 12 inputs: Main (1-2, stereo), BD SD RS/CP BT LT MT/HT CH/OH CY/CB (3-10, mono; paired
  voices share one output), Input (11-12, stereo). ARM per track (stored in `rytmRecorderArmed`, default Main), ARM ALL toggles
  every available track, RECORD / STOP, FOLDER reveals the last take. Meters: -60..0 dBFS peak, 1.5 s hold, clip LED latched until
  clicked. All stems come from one capture buffer, so they are sample-aligned; capture gaps up to 1 s are padded with silence and
  counted. Takes: `06 Recordings/RYTM/REC_RYTM_NN/REC_RYTM_NN_<TAG>.wav` (24-bit, device rate; `~/Music/RYTM` if the library is
  missing, `rytmRecorderRoot` default overrides), NN = next free, an existing take folder is never reused. The recorder opens its own
  capture of the device with the most "rytm" channels while the window is open (independent of CUE); in 2-channel USB mode only
  Main is available. Closing the window, unplugging, or a write error stops and saves the take. Not yet run with the Rytm attached.

- **Play** sends only MIDI Start (0xFA), **Continue** only 0xFB, **Stop** only 0xFC.
- **Clock out** (checkbox + BPM, 20–300): MIDI Timing Clock at 24 PPQN runs continuously, also while stopped;
  transport never touches it. On by default for every machine; setting is remembered per machine.
  If the destination disappears the ticks are held and the phase kept; they resume when it is back.
  The status line warns when Ableton Live is open (keep Live's Sync off for the same port).
- **Auto CUE** keeps the audio open whenever the machine is connected (launch, reconnect). Machine Stop never
  closes it; turning CUE off by hand pauses it until the next Play or CUE click.
- **Octatrack channels** (v30): one row per pair (T1–T8, Main, Cue; pairs are fixed at 1–2, 3–4, …, never 2–3), each with a
  three-way control `1–2 · 1 · 2`: the stereo pair, or its left / right channel as mono. Only one segment in the whole panel
  is selected at a time and that is what plays; the choice is stored in `octaChoice` (default Main 17–18) and the rows stay
  visible while the Octatrack is unplugged so it can be set in advance. The Stereo/Mono switch now exists only on the Deluge.
- **Octatrack Space key** (v38): while the pointer is over the Octatrack panel (app active, no click needed), Space sends Play,
  or Stop when the machine is playing (state as last received or sent), through `sendTransport(tag:)` like the keys. Held Space
  is swallowed (no repeats); Space typed in the BPM field and Space anywhere else pass through. Rytm/Deluge are not affected.
- **Rytm panel** (v37): same hardware look as the Octatrack with white light and a slightly lighter grey panel. The 12 pads are
  always shown (also unplugged, also in 2-channel USB mode) in the machine's 4 × 3 order. Click = `RytmMixerLink.playPad`:
  C4 note on the track's MIDI channel from the global dump (note off after 150 ms) + white flash fading over 0.7 s; nothing is
  sent or lit while Rytm MIDI is disconnected. Incoming note-ons from the Rytm (its pads / sequencer, if it transmits them) flash
  the pads of tracks on that channel. Option- or right-click = monitor that voice (the old plain click; soft ring marks it).
  Red LED = muted on the Rytm; green LED on Input L/R = sampler MON. Main Out / Inputs are keys in the Monitor column.
  Continue is sent only when its key is pressed; clock and transport code are unchanged.
- **Octatrack font** (v36): every Octatrack panel text uses the Elektron Pixel Font via `panelFont(size)` (PanelStyle.swift), snapped to 10/15/20/25 pt;
  `panelPixelText` swaps – · … (not in the font) for - / .... The bare build has no bundle, so it falls back to the system font;
  `--self-test` prints an `INFO:` line naming the font (run the installed binary to see `ElektronPixelFont`).
- **Octatrack panel look** (v34): 720 pt dark panel modelled on the hardware: rounded bevelled keys that glow orange when lit,
  routing grid T1/T2 … T7/T8 with Main/Cue as the last row (`octaGridLayout`), Track 8 / Cue as key pairs driving the hidden
  `track8Mode` / `cueMode` controls, Play/Continue/Stop as large keys (Play lit while the machine plays), orange checkboxes and
  volume fill. Popover is dark only for the Octatrack; Deluge and Rytm panels are unchanged. `--show-octa` opens it at launch.
- **Octatrack Shift-click** (v33): Shift-click a mono segment (L or R, any row incl. Main and Cue) to add or remove just that
  channel; several stay blue and each plays as its own signal centred in both speakers (`octaMonoMix` → `sumMonitorMix`), so
  1 + 2 is never turned into the 1–2 stereo pair. Shift-click on a pair adds or removes both of its channels; a pair key is lit
  whenever both its channels are picked.
- **Octatrack toggles** (v40): every key toggles. A plain click on an unlit key makes it the only choice; a plain click on a lit
  key turns it off (`octaClickToggling`) — the only lit key → silence, never a replacement; a pair lit by its two channels goes off
  as a whole. Replaces the v35 double-click cancel, which restored the selection from before the first click.
  The set is stored in `octaMonoChannels` (zero-based channels; absent = single `octaChoice`). Removing the last one = silence.
- **Transport lights** (v41): on the Octatrack and Rytm panels Play and Stop are lit from `TransportState.playing`
  (`transportLights`), the one state that sent and received Start / Continue / Stop update — Play while playing (Continue
  included), Stop while stopped, never both; neither while unknown. The Deluge panel keeps its Play-only light.
- **Octatrack channel lights + MIDI tracks** (v44): USB audio channel keys (pair / L / R) use `OctaChannelLight.audioKey` —
  green = in the USB stream and ready, red = monitored, grey = unassigned (machine unplugged / channel missing); click,
  click-again-off and Shift-click unchanged. A separate **MIDI tracks** row (M1–M8 = the Octatrack's own 8 MIDI tracks) uses
  `.midiKey` — green with the MIDI port connected, yellow = selected (click toggles, several allowed), grey without the port.
  MIDI track selection (`octaMIDITracks`, UserDefaults) is display only: it sends nothing and is unrelated to audio tracks,
  USB channels and MIDI channel numbers 1–16.
  Row labels T1–T8 / Main / Cue (v45) follow audio routing only (`octaPairLabelLight`, derived from `octaMonitoredChannels`):
  red when the row's L, R or pair is playing, else green (in the USB stream) or grey.
- **Square track keys** (v46): a row of eight identical square keys T1–T8 (`octaTrackKeyFrames`, `OctaTrackKeyMetrics`, cap radius 6)
  above the routing grid, labels underneath. Key, its label and the grid row label share `octaTrackLight`: red = L, R or pair
  playing > yellow = MIDI Track n selected > green = audio in the stream or MIDI port present > grey. Main / Cue labels: audio only.
  A square-key click is the track's pair-key click (`octaKeyClicked`, tag = pair × 3), so toggle and Shift-click are unchanged.
- **Mirrored hardware layout** (v54, replaces the v46 track-key row): `octaGridLayout(pairs:width:height:)` mirrors the MKII
  front panel — left `T1–T4 | pair | L | R`, right `L | R | pair | T5–T8`, then `MAIN | 17–18 | 17 | 18` left and
  `CUE | 19–20 | 19 | 20` right; channel numbers keep their order, only the right half's columns are mirrored. Track keys are
  compact black keys with a lit label only (no frame or underline). The centre is empty; Track 8 / Cue mode keys sit in it
  only on the MAIN / CUE row. Header: OCTATRACK MKII / AUDIO ROUTING, AUDIO | MIDI page keys (`octaShowsMIDI`), OCTABAM 20CH.
  The MIDI page holds the M1–M8 row (REMOTE became its own tab 2026-11-03). Routing, tags and click handling are unchanged.
- **Rytm performance mode** (2026-10-31, RytmPerformance.swift + RytmPerformanceSwitch.swift): SETTINGS → PERFORMANCE row under
  the machine controls with ECO | BALANCED | FULL keys (white LED on the chosen one, a leaf on ECO and by the title while ECO
  is on). The mode only paces drawing: `RytmUIClock.shared` is the single clock behind the boot / power-off frames, the
  MIXR and REC meters, the plug-in's waveform mark and finish check; each job names a channel (meter, visualization,
  padFeedback, animation, statusPoll) and the tier gives the rate: ECO 10 / 8 / 15 / 0 / 10 Hz, redraw only on change,
  hidden views skipped, no Core Animation pad fade (a 120 ms plain flash) and the boot shows its resting look; BALANCED
  30 / 24 / 60 / 30 / 20 Hz; FULL 60 / 60 / 60 / 60 / 20 Hz, every interval, hidden views included. A panel that is not
  on screen (closed popover, plug-in editor closed, window miniaturised) renders nothing in any mode; the clock idles at
  1 Hz to notice it coming back. MIDI, the clock generator, transport follow, kit polling and CUE never read the mode. The
  20 Hz transport poll stays in every mode because `followMachine` (AUTO CUE) depends on it; it redraws only on change.
  Stored in `rytmPerformanceMode` (BALANCED by default) and carried in the plug-in state. `RYTM_PERF_BENCH=<s>` in the
  environment runs ECO → BALANCED → FULL → HIDDEN for `s` seconds each and writes a table + CSV to
  ~/Documents/Research/reports (see ~/github/AvocadoRytm/docs/PERFORMANCE_MODE.md for the numbers).
- **Rytm finish** (v75, RytmFinish.swift): GREY | BLACK keys under the ANALOG RYTM MKII title (white LED on the chosen one,
  key sinks while held, applies on release). `RytmFinish` holds the semantic colours: panelBase GREY #8C8D91 / BLACK #2B2B2B,
  raisedTop/Bottom (mixer strips), recess, edgeHighlight/Shadow, divider, ink/inkSoft, and the NSAppearance (aqua on GREY so
  system label colours print dark). `applyRytmFinish` only repaints (panel, container appearance, check-box titles, detached
  mixer window), so audio, MIDI, clock, transport, mutes and the selected track are untouched. Screens (waveform, library
  tables, PADS inspector) stay darkAqua; LED colours are not part of a finish. UserDefaults `rytmFinish` (0 GREY default,
  1 BLACK), Mac only. `--render-rytm` writes every view as grey-… and black-….
- **Rytm pads** (v32): the Rytm panel shows the machine's 12 pads in its own 4 × 3 order (BD SD RS CP at the bottom,
  CH OH CY CB on top), lit green while the track is unmuted on the Rytm, dark when muted, white ring on the monitored
  voice (a pair such as RS/CP shares one USB channel, so both pads ring). Clicking a pad monitors that voice. Main Out
  stays a plain button (always audible); Input L / Input R turn green only while the Rytm sampler page has MON = ON.
  One `RytmMixerLink` (shared with the mixer window) polls the settings dump every 2 s for the mute mask (@0x0C) and the
  sampler MON flag (@0x1E), and reacts instantly to CC 94 (127 = muted, 0 = unmuted) on each track's MIDI channel. For the
  instant path set, on the Rytm, MIDI CONFIG → PORT CONFIG → MUTE DEST = INT+EXT and PARAM OUTPUT = CC; the "Tracks"
  header names a missing setting. Mute-mask bit order and the CC transmit are not yet confirmed on hardware.
- **Deluge panel** (v39): 560 pt charcoal (#2E2B2C) panel, dark popover. Header = the Synthstrom pixel logo (25 squares on
  11 × 10, quantised from DelugeFirmware `assets/DelugeLogo.png`; also the menu-bar mark) + `deluge`, USB AUDIO and MIDI LEDs,
  USB channel count and stream state. **USB ROUTING**: *Main Mix* ON/OFF lamps show the global SETTINGS › USB AUDIO › MAIN
  ("Main Mix on 1-2") only as the `song` report states it; without the report both stay hollow with a pointer to the menu. No
  firmware has a write command, so it is a readout, never a switch. *Monitor* Stereo/Mono pads + 8 mono / 4 stereo cream pads
  choose what this Mac plays (mono = both speakers), each with a green signal LED from the live input peaks; the pick persists
  (`delugeChoice`, `delugeMono`). With the `usb-song-report` firmware a read-only matrix lists the song's tracks: cyan cell =
  mono route, cyan bar = stereo pair, amber outline = route silenced because Main Mix holds 1–2, MIX dot = the per-track
  SELECT › USB › "Main Mix" bit (still in the Deluge's own outputs). Clicking a route monitors it (switches Stereo/Mono to
  match); routing itself is edited only on the Deluge. Without the report the panel says so. **MONITORING** adds a diagnosis line:
  no device / CUE off / no buffers / all channels silent / signal on other channels / volume 0 / output muted / playing to
  `<default output>`. `DelugeSongLink` polls `{"song":{"offset":0,"lines":8}}` (JSON sysex `F0 00 21 7B 01 04`) every second
  and refetches pages only when `rev` changes. `--show-deluge` opens the popover at launch.
  Page tabs (v75): a ROUTING pad key + round SYNTH · KIT · MIDI · CV keys like the machine's buttons (`DelugeRoundKeyCell`: grey off,
  red lit, label underneath; one lit at a time, `delugePage` = `DelugePage.rawValue`). ROUTING = everything above. **SYNTH**
  (2026-10-31, DelugeSynthPage.swift) replaced the v75 card preset browser (it showed card names that were never loaded; old file in
  `Backups/pre-synth-page/`). Only what the Deluge reports is shown as its state: the mirrored OLED (preset name as pixels, never
  parsed), Follow feedback CCs (solid knob arc) vs values only sent (dashed arc), the MIDIFollow.XML settings, received Start/Stop.
  Notes go to the clip last opened on the Deluge, knob CCs to the open / held clip (`MidiFollow::getActiveClip` vs
  `getSelectedOrActiveClip`). Track feedback (FEEDBACK = TRACK / TRACK+A with Follow track channels set) names the selected Follow
  track. Capabilities and limits: `~/Documents/Research/reports/Deluge SYNTH page - installed firmware capabilities 2026-10-31.md`.
  **KIT** = the kit pads. MIDI and CV are placeholders. `--render-deluge <dir>` draws tabs + SYNTH + KIT.
- Hot-plug: CoreMIDI setup notifications trigger an immediate endpoint refresh, plus a 2 s poll.

Measured 2026-10-25 through a virtual CoreMIDI sink: 20.833 ms mean tick interval, 49 µs worst deviation.

## Rytm button sprites (Rytm.app CFBundleVersion 63, 2026-11-01)

The MKII sprite pack lives in `Buttons/` and is drawn as delivered: the canvas is always a square (aspect kept), nothing is
cropped, stretched or recoloured on disk. What uses it:

- **Transport REC · PLAY · STOP** (`HardwareKeyCell.art`, Rytm panel only; the Octatrack keeps `drawLEDKeyBody`): idle sprite,
  pressed sprite while the mouse holds the key, and when lit the pack's active ring plus the printed symbol re-lit in the key's
  own LED colour. Colours and states come only from `rytmTransportLights`: STOP white while stopped, PLAY green while playing,
  REC red for the sequencer record mode (GRID / LIVE / STEP mirror) — never from the RECORDER view's audio take. The pack's
  active sprites are red for every key, so the ring is a mask (active − idle) tinted at draw time. MIDI is untouched.
- **Pads** (`RytmPad`): the blank pad sprite is the rubber (idle / pressed while held); LED colours, flash, boot light, ring and
  the selected-track label stay the panel's calibrated ones (`RytmPadLED`). GREY shows the sprite as is (#DADBDC, the grey
  machine); BLACK lays `RytmPadMaterial.tone` (58 % black) over it for the black machine's dark rubber. The coloured
  `pad_*_active` sprites are NOT used: their colours differ from the filmed LED colours.
- **Encoders** (`RytmKnob`): `encoder_idle` turned so its position dot points at the value; the value arc stays.

Not integrated, by design — every remaining sprite has its caption baked in (DejaVu-style bold, not the Elektron pixel font)
and the pack has no blank key body: `amp chromatic filter func fx lfo mixer mute no pads performance play_mode rec_tab
sample scene source track trig yes` and `step_01…16` (numbers baked in). Those keys keep the drawn `drawLEDKeyBody` look and
the pixel-font labels. `up/down/left/right` are text-free but the panel has no arrow keys. Without `Buttons/` next to the
binary (or in the bundle) every control falls back to the drawn look; the self-test requires the folder.
`--render-rytm` writes `transport-*`, `transport-play-held`, `pads-pressed` and `encoders` per finish for a visual check.

## Analog Rytm power sequence (v55)

- `RytmPower.swift`: `RytmConnectionTracker` (OFFLINE → CONNECTING → BOOTING → ONLINE → DISCONNECTED → OFFLINE; connect confirmed after 0.3 s
  of a present MIDI port, loss after 1.5 s missing) and `RytmBoot`, the OS 1.73 power-on timed from the owner's video IMG_7461.MOV:
  red/amber pad self-test, Elektron mark + "1.73", type-on "Analog Rytm MKII", magenta→white pad sweep 9 5 1 / 10 6 2 / 11 7 3 / 12 8 4.
- `RytmDisplay.swift`: the virtual screen (boot, main readout with BPM / transport / clock / last pad, RYTM OFFLINE).
- `RytmTransport.swift`: REC · PLAY · STOP after the MKII manual §11.1.2 / §11.3: RECORD = GRID, ⌥-PLAY = RECORD+PLAY (LIVE, again = quantize), ⌥-STOP = RECORD+STOP (STEP); PLAY pauses / resumes (pause = Stop on the wire, then Continue). LEDs: STOP white stopped, PLAY green playing (blinks paused, unverified), REC solid GRID / flash LIVE / double-blink STEP. The Rytm has no MIDI for record mode, so REC mirrors the machine; a pause from the machine's own PLAY arrives as Stop. `--render-rytm` writes transport-*.png.
- Fed from the 50 ms transport poll (`updateRytmPower`); a 60 Hz timer runs only during boot / power-off. Pads are built once and survive
  `reload()`, so popover switches and Refresh never replay. Pads are sent only while BOOTING/ONLINE; MIDI never waits on the animation.

## RYTM › SOUND (was SAMPLER / SMPL; SOUND tab 2026-10-31, Rytm.app CFBundleVersion 62)

Main views are PADS | SOUND | REC | MIXR | SDCR (Sidecar: the Raspberry Pi expander, see Sidecar*.swift). SOUND has two groups of pages:
- **Track pages:** TRIG | SRC | SMPL | FLTR | AMP | LFO, in the Rytm's own key order.
- **Separate group:** SAMPLING · LIBRARY · FX.

TRIG shows pattern data, not sound data, and is described in `RytmTrigParams.swift`. It has three blocks:
- **TRIG:** trig defaults.
- **EUCLID:** the Euclidean sequencer.
- **RETRIG · SETUP:** read only.

The values come from the pattern work buffer (SysEx 0x6A → 0x5A), which is polled only while TRIG is open. The parameter inventory is in `RYTM_SMPL_INVENTORY.md`.

## RYTM › SAMPLER (v58, 2026-10-31)

Per-track sound editor (SAMPLE / SYNTH / FILTER / AMP / LFO / SAMPLING / LIBRARY / +DRIVE; real waveforms, names and preview read from the +Drive) in `RytmSampler*.swift`. MIDI map, hardware-measured corrections and limits: `RYTM_SAMPLER.md`.

PADS mode keys PLAY / MUTE / CHRO / SCNE / PERF; SCNE / PERF show every Scene / Performance lock of the selected pad (grouped by track, base → target, live pressure) from the kit dump, in `RytmMacro*.swift`. Pool layout, evidence and the hardware confirmation steps: `RYTM_MACROS.md`. Hold SCNE / PERF = SCENE EDIT (cyan pads) / PERF EDIT (green); SCNE lights the active scene blue, PERF pads pink while pressed, CHRO pads coloured per octave (dark blue, violet, turquoise, yellow); scroll over the pads in CHRO = ±1 row (4 semitones), Shift ±1 semitone (notes 12–59).

## RYTM › SOUND › SECTIONS (2026-11-03)

The track's parameters in ten collapsible sections (SOUND · KIT, SYNTH, SAMPLE, FILTER, FILTER ENV, AMP, MODULATION, FX,
PERFORMANCE, SEQUENCER), all at one size, built from the existing tables and the shared `RytmSamplerLink`; double-click,
OPEN or Return shows a section full size. `RytmSections.swift` + `RytmSectionViews.swift`; map, gaps and the Max for Live
controller contract (`--rytm-sections-spec`, `RYTM_SECTIONS_CONTROLLERS.json`): `RYTM_SECTIONS.md`.

## Rytm keyboard control

Pads, trigs (local editor), transport, FUNC / TRK / YES / NO combos and encoders from the computer keyboard; ⌘K in the RYTM panel shows every key. Details, MIDI capability matrix and the hardware validation procedure: `RYTM_KEYBOARD.md`.
