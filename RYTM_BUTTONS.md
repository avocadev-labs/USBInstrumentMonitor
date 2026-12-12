# Rytm buttons: audit and the hardware key system (2026-11-01)

Audit of how the Analog Rytm MKII panel draws its keys and pads, the refactor that followed, and how to change a
button's look now. Behaviour was not changed: the refactored build renders the 84 `--render-rytm` snapshots within
panel-grain noise of the previous build (`Tools/compare_renders.swift`), the self-test passes (46 PASS, one new), and the
dev bundle launches from the new binary.

## Architecture (as found)

- One Swift / AppKit binary, no Xcode project. `build.sh` compiles every file listed in it with `swiftc`;
  `package_apps.sh` wraps the same binary as Octatrack.app, Rytm.app and DLG.app. Rytm.app is picked by the Info.plist
  `MonitorMachines` key, nothing else differs.
- Entry point `MonitorMain.swift` (copied to main.swift by the build): the menu-bar app, `--self-test`, `--render-rytm`,
  the keyboard tools.
- `LaneControls` (Monitor.swift) is the panel controller: audio lane, MIDI, clock, transport **and** every control.
  Each machine look is an extension on it (`adoptHardwareLook` in OctaPanel.swift, `adoptRytmLook` in RytmPanel.swift).
- Rytm keys were drawn by three unrelated pipelines: `NSButtonCell` subclasses drawn in code (every key), Core Animation
  layers (the 12 pads, `RytmPad`), and two hand-rolled `NSView`s that drew their own segmented keys (GREY | BLACK,
  ECO | BALANCED | FULL).

### What prevented button changes

1. **No owner.** Keys were constructed in ten places through seven near-identical private helpers (`key(…)`,
   `samplerKey`, `octaKey`, `styleOctaKey`, inline `OctaKeyCell()`), each choosing font size, light and type by hand.
2. **Literals everywhere.** The key body alone carried ~60 colour / geometry constants, the cell, the pads and the two
   switches more. Nothing could be changed in one place.
3. **Shared with the Octatrack.** `drawLEDKeyBody` in OctaStyle.swift drew both panels, so a Rytm-only change leaked into
   the Octatrack or needed a special case. Only the three transport keys ever got a Rytm-only path (`cell.art`).
4. **The sprite pack covers three shapes.** Only play / stop / record, the blank pad and the encoder are text-free; every
   other sprite has its caption baked in the wrong font, so those keys stayed drawn (README › *Rytm button sprites*).
   Sprites are also skipped silently when `Buttons/` is not next to the binary, which made edits look ineffective.
5. **Build drift.** `build.sh` writes to fixed `/private/tmp` paths and `package_apps.sh` copies from there; the
   installed binary had been built from a copy of the tree elsewhere. Re-run `./build.sh` before packaging, always.
6. Side finding: the cap fill colour of the drawn key is covered by the rubber gradient and shows only through its drop
   shadow; recolouring the cap means the `rubber…` tokens, not `capColor`.

## The system (as refactored)

| File | Holds |
|---|---|
| `HardwareKeyStyle.swift` | **Every visual value**: transport LED colours, `LEDLevel`, `HardwareKeyFamily` (function, mode, transport, navigation, pad, indicator; default lettering size + look per family), `HardwareKeyState` (level, pressed, dim, held, funcHeld), `HardwareKeyLook` (housing, cap, ring, rubber, legend, cell geometry, segment keys, sprite alphas), `HardwarePadLook` (pad body, LED fill and core, flash, boot light, ring, unpowered) |
| `HardwareKeys.swift` | The drawing: `drawLEDKeyBody` / `drawLEDLegend` (read a look), `HardwareKeyCell` (was `OctaKeyCell`; computes `visualState`), `HardwareTapKeyCell`, `HardwareKeySegments` (base of the GREY \| BLACK and ECO \| BALANCED \| FULL switches), `HardwareLitCell` + `setOctaLit`, `applyOctaCell`, and the one factory `hardwareKey(…)` / `styleHardwareKey(…)`; `hardwareKeySelfTest` |
| `RytmButtonArt.swift` | Sprite keys and encoder; `drawKey` takes the look for its alphas |
| `RytmPanel.swift` › `RytmPad` | Pad layers built from `HardwarePadLook.standard` |
| `RytmFinish.swift`, `RytmPerformanceSwitch.swift` | Thin `HardwareKeySegments` subclasses (typed `finish` / `mode`, `keyRect(_:)`, the ECO leaf) |
| `OctaStyle.swift` | Fonts, grid geometry, channel lights, checkbox, panel surface only |

Every key in the app is made by `hardwareKey` / `styleHardwareKey` with a family; `LaneControls.octaKey(title:action:family:…)`
is the panel's wrapper. The private helpers in the mixer, recorder, sampler, Octatrack remote and card windows now call
the factory and only add their frame / superview.

### Changing a button's look

1. Open `HardwareKeyStyle.swift`. Change a value in `HardwareKeyLook.standard` (every drawn key, both panels) or in
   `HardwarePadLook.standard` (the 12 pads). Family-specific looks go in `HardwareKeyFamily.look` (currently every
   family returns `.standard`; give a family its own `HardwareKeyLook` there).
2. States: `HardwareKeyCell.visualState` is what a look receives. `held` is set by `RytmHoldKey` once a long press fires;
   `funcHeld` is ⌥ down while the key is held. The standard look draws both like a plain press, on purpose, until the
   design pass decides their appearance. Disabled / unassigned = `dim`; lit = `level` (`.full`, `.edge`, `.dark`).
3. Sprite keys (REC · PLAY · STOP, pads, encoder) keep their PNGs in `Buttons/`; only alphas and the dim fraction are
   tokens. A new text-free sprite family is added the same way as `pad_01` (RytmButtonArt.swift).
4. Verify: `./build.sh`, `/private/tmp/DelugeUSBMonitor-mixer --self-test`, then render and diff (README › Commands).

## Still coupled (not touched, by design)

- `LaneControls` still owns audio, MIDI, clock and the controls together; its Rytm extensions are UI + glue. Pulling the
  Rytm view into its own controller is a separate task and was not needed to get single-point control of the look.
- The Deluge panel has its own pad / round key cells (DelugeStyle.swift) and is outside this pass.
- Stale artefacts at the tree root (five old `.app` bundles and four `.zip`s from 2026-10-25) are not part of the build;
  left for the user to delete.

## Recovery

- Git baseline `7e834d5` on `main` = the sources that built Rytm.app CFBundleVersion 63; this work is branch `button-system`.
- `Backups/pre-button-system/`: the same sources plus `Rytm-v63.bin` (the installed binary). Restore by copying the
  folder's files over the tree (or `git checkout main`) and running `./build.sh && ./package_apps.sh`.
- Removed as confirmed dead: `RytmMixerLink.stopPolling()`, `RytmUIClock.addRedraw(_:view:)` (no callers anywhere).

## Next: the button design pass, one family at a time

Suggested order: transport (sprites, already Rytm-only) → navigation (PADS | SOUND | REC | MIXR, CUE) → mode keys
(PLAY | MUTE | CHRO | SCNE | PERF, long press) → function keys → indicators (KBD, ?, GREY | BLACK, ECO | BALANCED | FULL) →
pads. Each family gets its own `HardwareKeyLook` in `HardwareKeyFamily.look`; render before / after with
`compare_renders` so only the family being designed changes.
