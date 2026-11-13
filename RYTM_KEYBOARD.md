# RYTM keyboard control

Keyboard control of the RYTM panel (Rytm.app, the shared monitor binary). Target: Analog Rytm MKII on OS 1.73. MIDI
facts come from the OS 1.72 manual, Appendix C (`Hardware/Setup Audio Instruments Manuals/…(OS 1.72).pdf`). Elektron's
release notes only go up to 1.72, so any 1.73 MIDI change is **unverified**. The tables at the end are generated from
the code (`DelugeUSBMonitor --keyboard-reference`; machine-readable registry: `--keyboard-capabilities`
→ `RYTM_KEYBOARD_CAPABILITIES.json`). Regenerate them after changing bindings.

## Architecture

| Brief component | Where |
|---|---|
| KeyboardEventNormalizer | `RytmKeyboardKeys.swift`: `RytmKeyInput.from(NSEvent)`, physical key codes (layout-independent, Hebrew too) |
| KeyboardLayoutManager | `RytmKeyboardBindings.swift`: `RytmKeyboardLayoutManager.defaults(padLayout:)`, letters or numpad pad layout |
| KeyboardContextResolver | `RytmKeyboardEngine.swift`: `RytmKeyContextResolver` |
| Gesture state machine | `RytmKeyboardEngine.swift`: holds, long press (pending short press), double tap, repeat filter, `releaseAll` |
| RytmActionDispatcher | `RytmKeyboardDispatcher.swift`: commands → `RytmKeyboardPerformer` |
| MIDICommandAdapter | `RytmKeyboardHost.swift`: `LaneControls: RytmKeyboardPerformer`, reusing the panel's click methods and `RytmMixerLink` |
| HardwareCapabilityRegistry | `RytmKeyboardActions.swift`: `RytmCapabilityRegistry`, classes A–E |
| KeyboardVisualFeedback | `RytmKeyboardViews.swift`: trig strip, ⌥ hints, Locate ring; pads light through the existing renderers |
| ShortcutConflictDetector | `RytmKeyboardBindings.swift`: `RytmShortcutConflictDetector` |
| KeyboardSettingsPersistence | `RytmKeyboardBindings.swift`: `RytmKeyboardSettings` (UserDefaults `rytmKeyboardPreset`, `rytmKeyboardCapture`, `rytmPadVelocity`), JSON export / import |
| Local step editor | `RytmLocalSequencer.swift` (UserDefaults `rytmLocalPattern`) |
| ⌘K reference / ⌘, preferences | `RytmKeyboardReference.swift`, drawn inside the panel (a separate window would close the transient popover) |
| GUIDE cheat sheet (⌘K lands here; the **?** key beside KBD opens it too) | `RytmKeyboardGuide.swift`: `RytmKeyGuideView.sections(bindings:query:)` from the live bindings, pads / trigs / banks / encoders collapsed to one row, class E dimmed, search filters; `--render-rytm` writes `*-keyboard-guide.png` |

Keys reach the panel through one app-local `NSEvent` monitor. There is no global hook and no Accessibility permission.
Key-downs count only while the RYTM panel window is key. Key-ups and modifier changes count from any window, so a key
released elsewhere never leaves a note stuck. A key does the same thing as the matching click: pad keys call
`rytmPadPressed` / `rytmPadReleased`, TRK + pad calls `selectRytmEditTrack`, mode keys call `applyRytmPadMode`,
transport keys call `rytmTransportPressed`, encoders turn the SOUND view's `RytmKnob`s (the knob's own `onChange`
sends CC / NRPN). Mouse pad hits now use the same app pad velocity (default 100, unchanged).

**Context priority:** text field / naming → modal, sheet or the ⌘K overlay → held TRK / RECORD / RTRG / YES / NO / FUNC
→ pad capture *or* sequencer layer (never both) → SOUND view → global. The first match wins, and one key event fires at
most one action. With capture off (⌘J, or the KBD key) only ⌘ shortcuts work. A text field always gets its keys. When
the panel opens, a text field that the popover focused by itself is unfocused, so it doesn't swallow keys.

**Indicator:** the **KBD** key beside GREY | BLACK is lit while capture is on. It reads **SEQ** with an orange LED while
the sequencer layer is on. Click it to toggle capture. The **?** key next to it opens the GUIDE tab of the reference
(same as ⌘K; click again or Esc closes it): four plain-language lines, then every bound key as a keycap with its action,
in two columns, from the bindings as they are now.

## Key map (letters layout)

| Area | Keys |
|---|---|
| Transport | Space Play / Pause · ⇧Space Stop · `\` RECORD (on release) · `\`+Space live rec (again = quantize) · `\`+⇧Space step rec · ⇧' tap tempo |
| Pads 1–12 | F G H J (1–4) · R T Y U (5–8) · 4 5 6 7 (9–12). Numpad layout: 1 2 3 Enter / 4 5 6 + / 7 8 9 − |
| Pad modes | Z PLAY · X MUTE · C CHRO · V SCNE (hold = SCENE EDIT) · B PERF (hold = PERF EDIT); ← → cycle modes |
| Held keys | `` ` `` TRK (`` ` ``+pad = select, `` ` ``+8 or double-tap `` ` `` = FX) · ⇧ FUNC (capture on; Caps Lock latch optional) · ; RTRG · Return YES · Delete NO |
| FUNC + | Z kit · X sound · C track · V pattern · B song menu · `\` copy · ' tap · ] scale · ; click · . quantize · / save project · N fixed vel · 1 fill · 2 cue fill · 3 chain · 0 song · pad (MUTE: preselect, applied on ⇧ release; PLAY: fixed velocity) |
| YES / NO + | Z X C V B = save / reload kit, sound, track, pattern, song |
| CHRO / PERF | ↑ ↓ octave (← → semitone) · PERF ↑ ↓ amount ±8 (⇧ ±32), M latch |
| Velocity | ⌥↑ ⌥↓ ±8 · N fixed velocity on / off |
| Encoders | ⌥1–⌥8 select · − / = turn (⇧ coarse) · 0 reset · SOUND view: ← → page, ↑ ↓ encoder |
| Sequencer layer (⌘E) | Q W E R T Y U I / A S D F G H J K = trigs 1–16 · [ ] page · ⌥[ ⌥] length · F1–F8 bank then trig = Program Change · while holding trig(s): − / = local p-lock, ← → micro, ↑ ↓ condition, `,` accent, `.` slide, `/` swing, L retrig, ⌥L rate, ⌥, retrig velocity |
| Edit | ⌘C copy · ⌘V paste · ⌘Delete clear · ⌘⇧ = whole pattern · ⌘Z undo (local edits only) |
| App | ⌘1–5 PADS / SOUND / REC / MIXR / SDCR · ⌘K reference · ⌘, preferences · ⌘J capture · ⌘E sequencer layer · Esc leave EDIT / sequencer / close overlay · hold ⌥ = key hints |

Copy / Paste / Clear target, resolved from the context: held trigs → those trigs; TRK held → track; ⌘⇧ → pattern;
otherwise the page. That is all in the local editor. Outside the sequencer layer the target is the scene, the
performance macro or the sound, and the app says plainly that no remote copy exists. Nothing is faked.

## Real hardware vs local

- **A, documented MIDI (sent):** pad notes (track channel, note 36, app velocity), CHRO notes 12–59 on AUTO, mute
  CC 94, performance CC 35–37 / 39–47 on the PERF CHANNEL (value = amount, 0 on release), Program Change for patterns,
  Start / Stop / Continue, SOUND knob CC / NRPN. **None of these keyboard paths was tested on hardware in this session**
  (the Rytm was not connected).
- **B, SysEx through existing code:** TRK + pad track select (settings dump write, confirmed by read-back).
- **C, app only:** modes, views, tap tempo (the app clock), record-mode mirror (the Rytm has no record-mode MIDI command),
  RTRG + pad (the app sends 1/16 notes at the clock BPM, not the Rytm's retrig engine).
- **D, local editor (not sent):** the whole sequencer layer: trigs, pages, length, p-locks, conditions, micro, accent,
  slide, swing, retrig, copy / paste / clear, undo. The strip says "LOCAL EDITOR, NOT SENT TO THE RYTM". A held trig plus an
  encoder writes a local lock and is never turned into a plain CC.
- **E, not on hardware (bound, so the keys are reserved):** FILL, CUE FILL, CHAIN, SONG mode, every FUNC menu,
  YES/NO save/reload, scene activation (CC 92 "Active Scene" is documented, but its value format is not, so nothing is
  sent), FX-track selection on the machine, remote copy of scene / perf / sound.

## Conflicts found and how they were resolved

1. **Tab = TRK (brief default) → `` ` ``.** TotalMixHotkey (`~/github/TotalMixHotkey`, Config.swift) takes Tab + T R O D A E
   system-wide, so TRK + pad 5 / 6 would toggle panels. The detector flags any Tab hold binding as unresolved.
2. **FUNC + PLAY (clear) / FUNC + STOP (paste) vs ⇧Space = Stop.** ⇧Space stays Stop, as the brief asks. Clear and paste
   moved to ⌘Delete and ⌘V. FUNC + RECORD (⇧`\`) is still Copy.
3. **FUNC + 4 = Song mode vs FUNC + pad 9.** The detector found this in my first draft; Song mode moved to FUNC + 0.
4. **Pad keys vs trig keys (R T Y U F G H J).** They live in exclusive layers, switched with ⌘E.
5. **Long vs short on V / B.** A pending short press fires on release; the long press fires after 450 ms. Never both.
6. **Hold keys with a tap meaning (`\` RECORD, Return YES, Delete NO).** The tap fires on release only if no combination used the key.
7. **⇧ as FUNC vs ⇧ = coarse on encoders and arrows.** FUNC bindings win; otherwise ⇧ means coarse.
8. **F1–F8.** They need fn, or "Use F1, F2… as standard function keys" (flagged for information).
9. **⇧Space with TotalMixHotkey running.** Its Shift+Space+T layer holds ⇧Space back until the next key or the release,
   so Stop arrives on release.

## Tests

`DelugeUSBMonitor --self-test` → 42 PASS (41 existing + `rytmKeyboardSelfTest`, `Tests/RytmKeyboardSelfTest.swift`):
the 12 pad and 16 trig keys, all five pad modes, FUNC combinations including MUTE preselect commit / cancel, TRK + pad
silent select, SCNE short / long, PERF amount and latch, CHRO octave bounds, note on/off pairing with repeats ignored,
CC / PC / velocity ranges, encoders and local p-locks, context copy / paste / clear and undo, double tap, REC chords,
transport, one action per key event, text / modal / capture-off protection, conflict matrix (both layouts), cancel on
disconnect (note offs + PERF 0, late key-ups silent), and preferences across a restart, export / import, and rejection
of a bad file. The MIDI is a mock: it proves the bytes the app would send, not what the Rytm did.

## Real Rytm validation (do once, Rytm on USB, OS 1.73)

1. Open the RYTM panel; KBD is lit. Hold ⌥: yellow key tags appear on the pads, mode keys and transport.
2. PLAY (Z): press and hold G. SD sounds and its pad flashes; release it, and its note off arrives (check with a MIDI monitor). Press F + G + H together: three notes, no hangs.
3. MUTE (X): tap R. BT goes dark on the Rytm and in the app. Hold ⇧, tap F and G (labelled PRE), release ⇧: both toggle.
4. `` ` `` + J: the Rytm's selected track becomes CP and the status says "selected on the Rytm" (read-back).
5. CHRO (C): ↑ then F. The Rytm plays the active track an octave higher (needs AUTO CHANNEL set).
6. PERF (B): GLOBAL › MIDI CONFIG › CHANNELS › PERF CHANNEL set. Hold F: macro 1 moves on the Rytm's screen;
   release: back to 0. Repeat with M (latch).
7. Space / ⇧Space start and stop the Rytm (TRANSPORT RECEIVE on). `\` + Space lights REC as LIVE on the panel. Set it on the machine too.
8. SOUND (⌘2), FLTR page (→): ⌥1, then = ×5. The FRQ knob moves on the Rytm and its dot turns white.
9. ⌘E, F1, then Q: the Rytm jumps to pattern A01 (PRG CH RECEIVE on).
10. Hold G, unplug the USB: the note stops. The status says "Rytm MIDI disconnected: held keys released".
Write down each step that fails, then set `hardwareTested: true` only for the paths that passed (`RytmCapabilityRegistry`).

## Changelog

New: `RytmKeyboardKeys.swift`, `RytmKeyboardActions.swift`, `RytmKeyboardBindings.swift`, `RytmKeyboardEngine.swift`,
`RytmLocalSequencer.swift`, `RytmKeyboardDispatcher.swift`, `RytmKeyboardViews.swift`, `RytmKeyboardHost.swift`,
`RytmKeyboardReference.swift`, `RytmKeyboardReport.swift`, `Tests/RytmKeyboardSelfTest.swift`, this file,
`RYTM_KEYBOARD_CAPABILITIES.json`.
Changed (hooks only): `Monitor.swift` (the `rytmKeyboard` property, creation, self-test, `--keyboard-*` flags) ·
`RytmMixer.swift` (optional note velocity, default 100) · `RytmMacroViews.swift` (pad velocity, trig-strip height and
placement) · `RytmPanel.swift` (PRE labels, strip refresh, KBD key frame) · `RytmTransport.swift` (disconnect hook) ·
`RytmSamplerWorkspace.swift` / `RytmSamplerViews.swift` (keyboard page / knob API) · `RytmSnapshots.swift` (KBD key in
the header render) · `build.sh`. Backup before the change: `Backups/pre-keyboard/`.

Preserved: the pad look, colours and layout; view and mode keys; header key sizes; mouse behaviour (velocity 100 by
default); MIDI link, polling and sync; transport; all 41 earlier self-tests. No existing shortcut changed. Octa's
Space-on-hover is Octatrack-only.

Known limits: on the Rytm itself, CHRO ↑ ↓ moves one pad row; here they move an octave, as the brief asks
(scroll still moves a row). With several PERF pads held, only the last one lights pink. The trig strip shows only the
editing track.

### Default key map (letters pad layout)

| Context | Key | Action | MIDI class |
|---|---|---|---|
| Global | `Space` | Play / Pause | A |
| Global | `⇧Space` | Stop | A |
| Global | `Esc` | Dismiss / cancel | C |
| Global | `↑` | Arrow up (context) | C |
| Global | `↓` | Arrow down (context) | C |
| Global | `←` | Arrow left (context) | C |
| Global | `→` | Arrow right (context) | C |
| Global | `[` | Previous pattern page | D |
| Global | `]` | Next pattern page | D |
| Global | `⌥[` | Pattern length −16 | D |
| Global | `⌥]` | Pattern length +16 | D |
| Global | `⌘K` | Keyboard shortcut reference | C |
| Global | `⌘,` | Keyboard preferences | C |
| Global | `⌘J` | Keyboard capture on / off | C |
| Global | `⌘E` | Sequencer keyboard layer on / off | C |
| Global | `⌘C` | Copy (context) | D |
| Global | `⌘V` | Paste (context) | D |
| Global | `⌘Delete` | Clear (context) | D |
| Global | `⌘Z` | Undo (local edits) | D |
| Global | `⌥↑` | Pad velocity + | C |
| Global | `⌥↓` | Pad velocity − | C |
| Global | `N` | Fixed velocity on / off | C |
| Global | `M` | PERF latch on / off | C |
| Global | `-` | Encoder − (⇧ coarse) | A |
| Global | `=` | Encoder + (⇧ coarse) | A |
| Global | `0` | Encoder reset | A |
| Global | ``` | TRK (hold) | C |
| Global | `Return` | YES (hold) | C |
| Global | `Delete` | NO (hold) | C |
| Global | `\` | RECORD (hold) | C |
| Global | `;` | RTRG (hold) | C |
| Global | `` (double-tap)` | Select FX track | C |
| Global | `⌘1` | PADS view | C |
| Global | `⌘2` | SOUND view | C |
| Global | `⌘3` | REC view | C |
| Global | `⌘4` | MIXR view | C |
| Global | `⌘5` | SDCR view | C |
| Global | `Z` | PLAY pad mode | C |
| Global | `X` | MUTE pad mode | C |
| Global | `C` | CHRO pad mode | C |
| Global | `V` | SCNE pad mode | C |
| Global | `B` | PERF pad mode | C |
| Global | `V (hold)` | SCENE EDIT (long press) | C |
| Global | `B (hold)` | PERF EDIT (long press) | C |
| Global | `F1` | Bank A | A |
| Global | `F2` | Bank B | A |
| Global | `F3` | Bank C | A |
| Global | `F4` | Bank D | A |
| Global | `F5` | Bank E | A |
| Global | `F6` | Bank F | A |
| Global | `F7` | Bank G | A |
| Global | `F8` | Bank H | A |
| Global | `⌥1` | Select encoder 1 | C |
| Global | `⌥2` | Select encoder 2 | C |
| Global | `⌥3` | Select encoder 3 | C |
| Global | `⌥4` | Select encoder 4 | C |
| Global | `⌥5` | Select encoder 5 | C |
| Global | `⌥6` | Select encoder 6 | C |
| Global | `⌥7` | Select encoder 7 | C |
| Global | `⌥8` | Select encoder 8 | C |
| Pad capture | `F` | Pad 1 (BD) | A |
| Pad capture | `G` | Pad 2 (SD) | A |
| Pad capture | `H` | Pad 3 (RS) | A |
| Pad capture | `J` | Pad 4 (CP) | A |
| Pad capture | `R` | Pad 5 (BT) | A |
| Pad capture | `T` | Pad 6 (LT) | A |
| Pad capture | `Y` | Pad 7 (MT) | A |
| Pad capture | `U` | Pad 8 (HT) | A |
| Pad capture | `4` | Pad 9 (CH) | A |
| Pad capture | `5` | Pad 10 (OH) | A |
| Pad capture | `6` | Pad 11 (CY) | A |
| Pad capture | `7` | Pad 12 (CB) | A |
| Sequencer layer | `Q` | Trig 1 | D |
| Sequencer layer | `W` | Trig 2 | D |
| Sequencer layer | `E` | Trig 3 | D |
| Sequencer layer | `R` | Trig 4 | D |
| Sequencer layer | `T` | Trig 5 | D |
| Sequencer layer | `Y` | Trig 6 | D |
| Sequencer layer | `U` | Trig 7 | D |
| Sequencer layer | `I` | Trig 8 | D |
| Sequencer layer | `A` | Trig 9 | D |
| Sequencer layer | `S` | Trig 10 | D |
| Sequencer layer | `D` | Trig 11 | D |
| Sequencer layer | `F` | Trig 12 | D |
| Sequencer layer | `G` | Trig 13 | D |
| Sequencer layer | `H` | Trig 14 | D |
| Sequencer layer | `J` | Trig 15 | D |
| Sequencer layer | `K` | Trig 16 | D |
| Sequencer layer | `,` | Trig accent | D |
| Sequencer layer | `.` | Trig slide | D |
| Sequencer layer | `/` | Trig swing | D |
| Sequencer layer | `L` | Trig retrig on / off | D |
| Sequencer layer | `⌥L` | Trig retrig rate | D |
| Sequencer layer | `⌥,` | Trig retrig velocity curve | D |
| SOUND view | `←` | Previous parameter page | C |
| SOUND view | `→` | Next parameter page | C |
| SOUND view | `↑` | Previous encoder | C |
| SOUND view | `↓` | Next encoder | C |
| TRK held | `` + F` | TRK + Pad 1: select BD | B |
| TRK held | `` + G` | TRK + Pad 2: select SD | B |
| TRK held | `` + H` | TRK + Pad 3: select RS | B |
| TRK held | `` + J` | TRK + Pad 4: select CP | B |
| TRK held | `` + R` | TRK + Pad 5: select BT | B |
| TRK held | `` + T` | TRK + Pad 6: select LT | B |
| TRK held | `` + Y` | TRK + Pad 7: select MT | B |
| TRK held | `` + U` | TRK + Pad 8: select HT | B |
| TRK held | `` + 4` | TRK + Pad 9: select CH | B |
| TRK held | `` + 5` | TRK + Pad 10: select OH | B |
| TRK held | `` + 6` | TRK + Pad 11: select CY | B |
| TRK held | `` + 7` | TRK + Pad 12: select CB | B |
| TRK held | `` + 8` | Select FX track | C |
| FUNC held | `FUNC(⇧) + F` | FUNC + Pad 1 (BD) | A |
| FUNC held | `FUNC(⇧) + G` | FUNC + Pad 2 (SD) | A |
| FUNC held | `FUNC(⇧) + H` | FUNC + Pad 3 (RS) | A |
| FUNC held | `FUNC(⇧) + J` | FUNC + Pad 4 (CP) | A |
| FUNC held | `FUNC(⇧) + R` | FUNC + Pad 5 (BT) | A |
| FUNC held | `FUNC(⇧) + T` | FUNC + Pad 6 (LT) | A |
| FUNC held | `FUNC(⇧) + Y` | FUNC + Pad 7 (MT) | A |
| FUNC held | `FUNC(⇧) + U` | FUNC + Pad 8 (HT) | A |
| FUNC held | `FUNC(⇧) + 4` | FUNC + Pad 9 (CH) | A |
| FUNC held | `FUNC(⇧) + 5` | FUNC + Pad 10 (OH) | A |
| FUNC held | `FUNC(⇧) + 6` | FUNC + Pad 11 (CY) | A |
| FUNC held | `FUNC(⇧) + 7` | FUNC + Pad 12 (CB) | A |
| FUNC held | `FUNC(⇧) + Z` | KIT MENU (FUNC + PLAY MODE) | E |
| FUNC held | `FUNC(⇧) + X` | SOUND MENU (FUNC + MUTE) | E |
| FUNC held | `FUNC(⇧) + C` | TRACK MENU (FUNC + CHRO) | E |
| FUNC held | `FUNC(⇧) + V` | PATTERN MENU (FUNC + SCNE) | E |
| FUNC held | `FUNC(⇧) + B` | SONG MENU (FUNC + PERF) | E |
| FUNC held | `FUNC(⇧) + \` | Copy (context) | D |
| FUNC held | `FUNC(⇧) + '` | Tap tempo (FUNC + TEMPO) | C |
| FUNC held | `FUNC(⇧) + ]` | SCALE SETUP (FUNC + PAGE) | E |
| FUNC held | `FUNC(⇧) + ;` | CLICK TRACK (FUNC + RTRG) | E |
| FUNC held | `FUNC(⇧) + .` | QUANTIZE SETUP (FUNC + TRIG) | E |
| FUNC held | `FUNC(⇧) + /` | SAVE PROJECT (FUNC + GLOBAL SETTINGS) | E |
| FUNC held | `FUNC(⇧) + N` | FIXED VELOCITY (FUNC + FIX) | E |
| FUNC held | `FUNC(⇧) + 1` | Fill | E |
| FUNC held | `FUNC(⇧) + 2` | Cue fill | E |
| FUNC held | `FUNC(⇧) + 3` | Chain mode | E |
| FUNC held | `FUNC(⇧) + 0` | Song mode | E |
| YES held | `Return + Z` | Save KIT (YES + PLAY MODE) | E |
| YES held | `Return + X` | Save SOUND (YES + MUTE) | E |
| YES held | `Return + C` | Save TRACK (YES + CHRO) | E |
| YES held | `Return + V` | Save PATTERN (YES + SCNE) | E |
| YES held | `Return + B` | Save SONG (YES + PERF) | E |
| NO held | `Delete + Z` | Reload KIT (NO + PLAY MODE) | E |
| NO held | `Delete + X` | Reload SOUND (NO + MUTE) | E |
| NO held | `Delete + C` | Reload TRACK (NO + CHRO) | E |
| NO held | `Delete + V` | Reload PATTERN (NO + SCNE) | E |
| NO held | `Delete + B` | Reload SONG (NO + PERF) | E |
| RECORD held | `\ + Space` | RECORD + PLAY: live recording (again: quantize) | C |
| RECORD held | `\ + ⇧Space` | RECORD + STOP: step recording | C |

### Pad keys by pad mode

| Pad mode | Class | What is sent |
|---|---|---|
| PLAY | A | Note on/off, note 36 on the track's MIDI channel (manual 8.6 / C.8: a track channel triggers its sound). Velocity = app pad velocity. |
| MUTE | A | CC 94 Track Mute (manual C.3) on the track's channel, 127 = mute, 0 = unmute. Never sends a note. |
| CHRO | A | Notes 12–59 on the AUTO channel play the active track chromatically (manual C.8). |
| SCNE | C | Inspects the scene's locks from the kit dump (read-only SysEx request). Scene activation over MIDI: see YES in SCNE. |
| PERF | A | CC 35–37, 39–47 = Performance 1–12 (manual C.4) on the PERF CHANNEL read from GLOBAL; value = PERF amount, 0 on release. |

### Capability matrix (every action)

| Action | Class | Evidence | Tested on hardware |
|---|---|---|---|
| Play / Pause | A · documented MIDI | MIDI realtime Start / Continue (0xFA / 0xFB) with pause = Stop; needs TRANSPORT RECEIVE on the Rytm. | no |
| Stop | A · documented MIDI | MIDI realtime Stop (0xFC). | no |
| RECORD (grid recording) | C · app action | Record mode is mirrored in the app (RytmTransport.swift); the Rytm has no MIDI command for it. Play/Stop parts are MIDI realtime. | no |
| RECORD + PLAY: live recording (again: quantize) | C · app action | Record mode is mirrored in the app (RytmTransport.swift); the Rytm has no MIDI command for it. Play/Stop parts are MIDI realtime. | no |
| RECORD + STOP: step recording | C · app action | Record mode is mirrored in the app (RytmTransport.swift); the Rytm has no MIDI command for it. Play/Stop parts are MIDI realtime. | no |
| Tap tempo (FUNC + TEMPO) | C · app action | Sets the app's MIDI clock BPM from taps (the Rytm follows only when it syncs to clock). | no |
| Fill | E · not on hardware | FILL is a panel function (YES + PAGE / PAGE hold); no MIDI or SysEx command exists. | no |
| Cue fill | E · not on hardware | FILL is a panel function (YES + PAGE / PAGE hold); no MIDI or SysEx command exists. | no |
| Chain mode | E · not on hardware | Chain and Song mode are panel functions; no documented MIDI command. | no |
| Song mode | E · not on hardware | Chain and Song mode are panel functions; no documented MIDI command. | no |
| Pad 1 (BD) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 2 (SD) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 3 (RS) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 4 (CP) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 5 (BT) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 6 (LT) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 7 (MT) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 8 (HT) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 9 (CH) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 10 (OH) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 11 (CY) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| Pad 12 (CB) | A · documented MIDI | Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only. | no |
| FUNC + Pad 1 (BD) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 2 (SD) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 3 (RS) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 4 (CP) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 5 (BT) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 6 (LT) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 7 (MT) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 8 (HT) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 9 (CH) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 10 (OH) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 11 (CY) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| FUNC + Pad 12 (CB) | A · documented MIDI | MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad. | no |
| TRK + Pad 1: select BD | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 2: select SD | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 3: select RS | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 4: select CP | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 5: select BT | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 6: select LT | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 7: select MT | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 8: select HT | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 9: select CH | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 10: select OH | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 11: select CY | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| TRK + Pad 12: select CB | B · SysEx (existing code) | Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back. | no |
| Select FX track | C · app action | Shows the FX track's parameters (SOUND › FX). The Rytm's own FX selection is not remote-controllable. | no |
| PLAY pad mode | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| MUTE pad mode | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| CHRO pad mode | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| SCNE pad mode | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| PERF pad mode | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| SCENE EDIT (long press) | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| PERF EDIT (long press) | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| Pad velocity + | C · app action | Velocity the app sends with pad notes (keyboard and mouse). | no |
| Pad velocity − | C · app action | Velocity the app sends with pad notes (keyboard and mouse). | no |
| Fixed velocity on / off | C · app action | Velocity the app sends with pad notes (keyboard and mouse). | no |
| PERF latch on / off | C · app action | App-side latch: the PERF CC stays at the amount until pressed again. | no |
| PADS view | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| SOUND view | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| REC view | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| MIXR view | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| SDCR view | C · app action | App pad mode / view, as the click does. Nothing is sent. | no |
| TRK (hold) | C · app action | Modifier for combinations; sends nothing itself. | no |
| FUNC (hold) | C · app action | Modifier for combinations; sends nothing itself. | no |
| YES (hold) | C · app action | Modifier for combinations; sends nothing itself. | no |
| NO (hold) | C · app action | Modifier for combinations; sends nothing itself. | no |
| RECORD (hold) | C · app action | Modifier for combinations; sends nothing itself. | no |
| RTRG (hold) | C · app action | Modifier for combinations; sends nothing itself. | no |
| YES / confirm | C · app action | Contextual navigation inside the app. | no |
| NO / back | C · app action | Contextual navigation inside the app. | no |
| Dismiss / cancel | C · app action | Contextual navigation inside the app. | no |
| Arrow up (context) | C · app action | Contextual navigation inside the app. | no |
| Arrow down (context) | C · app action | Contextual navigation inside the app. | no |
| Arrow left (context) | C · app action | Contextual navigation inside the app. | no |
| Arrow right (context) | C · app action | Contextual navigation inside the app. | no |
| Trig 1 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 2 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 3 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 4 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 5 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 6 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 7 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 8 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 9 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 10 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 11 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 12 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 13 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 14 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 15 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Trig 16 | D · local editor only | Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A). | no |
| Bank A | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Bank B | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Bank C | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Bank D | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Bank E | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Bank F | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Bank G | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Bank H | A · documented MIDI | Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO). | no |
| Previous pattern page | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Next pattern page | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Trig accent | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Trig slide | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Trig swing | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Trig retrig on / off | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Trig retrig rate | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Trig retrig velocity curve | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Pattern length −16 | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Pattern length +16 | D · local editor only | Local step editor only; the Rytm's pattern is not changed. | no |
| Select encoder 1 | C · app action | Selects a SOUND knob / page. | no |
| Select encoder 2 | C · app action | Selects a SOUND knob / page. | no |
| Select encoder 3 | C · app action | Selects a SOUND knob / page. | no |
| Select encoder 4 | C · app action | Selects a SOUND knob / page. | no |
| Select encoder 5 | C · app action | Selects a SOUND knob / page. | no |
| Select encoder 6 | C · app action | Selects a SOUND knob / page. | no |
| Select encoder 7 | C · app action | Selects a SOUND knob / page. | no |
| Select encoder 8 | C · app action | Selects a SOUND knob / page. | no |
| Encoder + (⇧ coarse) | A · documented MIDI | CC / NRPN of the selected knob's parameter on the track channel (manual C.5–C.7, existing RytmSamplerLink). While a trig is held: local p-lock only (D). | no |
| Encoder − (⇧ coarse) | A · documented MIDI | CC / NRPN of the selected knob's parameter on the track channel (manual C.5–C.7, existing RytmSamplerLink). While a trig is held: local p-lock only (D). | no |
| Encoder reset | A · documented MIDI | CC / NRPN of the selected knob's parameter on the track channel (manual C.5–C.7, existing RytmSamplerLink). While a trig is held: local p-lock only (D). | no |
| Previous encoder | C · app action | Selects a SOUND knob / page. | no |
| Next encoder | C · app action | Selects a SOUND knob / page. | no |
| Previous parameter page | C · app action | Selects a SOUND knob / page. | no |
| Next parameter page | C · app action | Selects a SOUND knob / page. | no |
| Copy (context) | D · local editor only | Local step editor targets (trig, page, track, pattern). Scene / perf / sound targets: E, no remote copy exists. | no |
| Paste (context) | D · local editor only | Local step editor targets (trig, page, track, pattern). Scene / perf / sound targets: E, no remote copy exists. | no |
| Clear (context) | D · local editor only | Local step editor targets (trig, page, track, pattern). Scene / perf / sound targets: E, no remote copy exists. | no |
| Undo (local edits) | D · local editor only | Undoes local step-editor edits only; never anything already on the Rytm. | no |
| KIT MENU (FUNC + PLAY MODE) | E · not on hardware | FUNC + PLAY MODE opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| SOUND MENU (FUNC + MUTE) | E · not on hardware | FUNC + MUTE opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| TRACK MENU (FUNC + CHRO) | E · not on hardware | FUNC + CHRO opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| PATTERN MENU (FUNC + SCNE) | E · not on hardware | FUNC + SCNE opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| SONG MENU (FUNC + PERF) | E · not on hardware | FUNC + PERF opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| SAVE PROJECT (FUNC + GLOBAL SETTINGS) | E · not on hardware | FUNC + GLOBAL SETTINGS opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| SCALE SETUP (FUNC + PAGE) | E · not on hardware | FUNC + PAGE opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| CLICK TRACK (FUNC + RTRG) | E · not on hardware | FUNC + RTRG opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| QUANTIZE SETUP (FUNC + TRIG) | E · not on hardware | FUNC + TRIG opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| FIXED VELOCITY (FUNC + FIX) | E · not on hardware | FUNC + FIX opens a menu on the Rytm's screen; no MIDI or SysEx command opens it. | no |
| Save KIT (YES + PLAY MODE) | E · not on hardware | YES + PLAY MODE saves on the machine; no verified remote save command. | no |
| Save SOUND (YES + MUTE) | E · not on hardware | YES + MUTE saves on the machine; no verified remote save command. | no |
| Save TRACK (YES + CHRO) | E · not on hardware | YES + CHRO saves on the machine; no verified remote save command. | no |
| Save PATTERN (YES + SCNE) | E · not on hardware | YES + SCNE saves on the machine; no verified remote save command. | no |
| Save SONG (YES + PERF) | E · not on hardware | YES + PERF saves on the machine; no verified remote save command. | no |
| Reload KIT (NO + PLAY MODE) | E · not on hardware | NO + PLAY MODE reloads on the machine; no verified remote reload command. | no |
| Reload SOUND (NO + MUTE) | E · not on hardware | NO + MUTE reloads on the machine; no verified remote reload command. | no |
| Reload TRACK (NO + CHRO) | E · not on hardware | NO + CHRO reloads on the machine; no verified remote reload command. | no |
| Reload PATTERN (NO + SCNE) | E · not on hardware | NO + SCNE reloads on the machine; no verified remote reload command. | no |
| Reload SONG (NO + PERF) | E · not on hardware | NO + PERF reloads on the machine; no verified remote reload command. | no |
| Keyboard capture on / off | C · app action | App setting / window. | no |
| Sequencer keyboard layer on / off | C · app action | App setting / window. | no |
| Keyboard shortcut reference | C · app action | App setting / window. | no |
| Keyboard preferences | C · app action | App setting / window. | no |

### Conflict matrix of the default map

| Kind | Status | Detail |
|---|---|---|
| functionKeys | resolved by design | F1 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| functionKeys | resolved by design | F2 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| functionKeys | resolved by design | F3 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| functionKeys | resolved by design | F4 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| functionKeys | resolved by design | F5 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| functionKeys | resolved by design | F6 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| functionKeys | resolved by design | F7 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| functionKeys | resolved by design | F8 needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'. |
| layerShadow | resolved by design | ←: SOUND view wins over Global (Arrow left (context)). |
| layerShadow | resolved by design | ↑: SOUND view wins over Global (Arrow up (context)). |
| layerShadow | resolved by design | →: SOUND view wins over Global (Arrow right (context)). |
| layerShadow | resolved by design | ↓: SOUND view wins over Global (Arrow down (context)). |
| longShort | resolved by design | B: short press fires on release, long press after the hold time; never both. |
| longShort | resolved by design | V: short press fires on release, long press after the hold time; never both. |
| rollover | resolved by design | \ + ⇧Space needs three keys at once; cheap keyboards may ghost. |
| textEntry | resolved by design | - types text: inactive while a text field has focus. |
| textEntry | resolved by design | 0 types text: inactive while a text field has focus. |
| textEntry | resolved by design | ; types text: inactive while a text field has focus. |
| textEntry | resolved by design | = types text: inactive while a text field has focus. |
| textEntry | resolved by design | B types text: inactive while a text field has focus. |
| textEntry | resolved by design | B types text: inactive while a text field has focus. |
| textEntry | resolved by design | C types text: inactive while a text field has focus. |
| textEntry | resolved by design | Delete types text: inactive while a text field has focus. |
| textEntry | resolved by design | M types text: inactive while a text field has focus. |
| textEntry | resolved by design | N types text: inactive while a text field has focus. |
| textEntry | resolved by design | Return types text: inactive while a text field has focus. |
| textEntry | resolved by design | Space types text: inactive while a text field has focus. |
| textEntry | resolved by design | V types text: inactive while a text field has focus. |
| textEntry | resolved by design | V types text: inactive while a text field has focus. |
| textEntry | resolved by design | X types text: inactive while a text field has focus. |
| textEntry | resolved by design | Z types text: inactive while a text field has focus. |
| textEntry | resolved by design | [ types text: inactive while a text field has focus. |
| textEntry | resolved by design | \ types text: inactive while a text field has focus. |
| textEntry | resolved by design | ] types text: inactive while a text field has focus. |
| textEntry | resolved by design | ` types text: inactive while a text field has focus. |
| textEntry | resolved by design | ` types text: inactive while a text field has focus. |
| textEntry | resolved by design | ⇧Space types text: inactive while a text field has focus. |

