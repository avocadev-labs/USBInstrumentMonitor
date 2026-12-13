import Foundation

/// Rytm keyboard control tests (`--self-test`): engine + dispatcher end to end against a MIDI mock. A mock that records
/// bytes proves what the app WOULD send; it never proves the Rytm did anything (RYTM_KEYBOARD.md has the hardware procedure).

/// MIDI mock transport + panel stand-in. Pads use the real `RytmNoteGate`, so note on / off pairing is the shipping logic.
private final class MockRytmPanel: RytmKeyboardPerformer {
    var padMode = RytmPadMode.play, padEditing = false, currentView = RytmView.pads, editTrack = 0
    var connected = true
    var sent: [[UInt8]] = []
    var calls: [String] = []
    var said = ""
    var gate = RytmNoteGate()
    var chromaticBase = RytmChromatic.defaultBase
    let perfChannel: UInt8 = 13, autoChannel: UInt8 = 15
    private func send(_ bytes: [UInt8]) -> Bool { guard connected else { return false }; sent.append(bytes); return true }

    func padDown(_ pad: Int, velocity: UInt8?) {
        calls.append("padDown \(pad)")
        switch padMode {
        case .play: _ = send(gate.press(pad: pad, channel: UInt8(pad), note: 36, velocity: velocity ?? 100))
        case .mute: toggleMute(pad)
        case .chromatic: _ = send(gate.press(pad: pad, channel: autoChannel, note: UInt8(chromaticBase + pad)))
        case .scene, .performance: break
        }
    }
    func padUp(_ pad: Int) { calls.append("padUp \(pad)"); if let off = gate.release(pad: pad) { _ = send(off) } }
    func toggleMute(_ track: Int) { calls.append("mute \(track)"); _ = send([0xB0 | UInt8(track), 94, 127]) }
    func showMutePreselect(_ pads: Set<Int>) { calls.append("preselect \(pads.sorted())") }
    func selectTrack(_ track: Int) { calls.append("select \(track)"); editTrack = track }
    func selectFXTrack() { calls.append("select FX") }
    func padModeKey(_ mode: RytmPadMode, hold: Bool) {
        calls.append("mode \(mode.title)\(hold ? " hold" : "")")
        (padMode, padEditing) = rytmPadModeAfter(key: mode, hold: hold, mode: padMode, editing: padEditing)
    }
    func showView(_ view: RytmView) { calls.append("view \(view.title)"); currentView = view }
    func transport(_ key: RytmTransportKey, recordHeld: Bool) { calls.append("transport \(key)\(recordHeld ? "+REC" : "")") }
    func pressTapTempo() { calls.append("tap") }
    func shiftChromatic(steps: Int, semitone: Bool) {
        calls.append("chro \(steps)\(semitone ? "s" : "")")
        chromaticBase = RytmChromatic.base(after: chromaticBase, steps: steps, semitone: semitone)
    }
    func sendPerformance(macro: Int, value: Int) -> String? { send(rytmPerformanceCC(channel: perfChannel, macro: macro, value: value)) ? nil : "offline" }
    func programChange(_ program: Int) -> String? { send(rytmProgramChange(channel: autoChannel, program: program)) ? nil : "offline" }
    func retrig(pad: Int, on: Bool) { calls.append("retrig \(pad) \(on)") }
    func soundPage(step: Int) -> String { calls.append("page \(step)"); return "" }
    func encoderInfo(_ index: Int) -> RytmEncoderInfo? { RytmEncoderInfo(label: "FLTR FRQ", value: 64, range: 0...127) }
    func adjustEncoder(_ index: Int, steps: Int, coarse: Bool) -> String { calls.append("enc \(index) \(steps)\(coarse ? " coarse" : "")"); return "" }
    func resetEncoder(_ index: Int) -> String { calls.append("reset \(index)"); return "" }
    func say(_ text: String) { said = text }
    func sequencerChanged() {}
    func keyboardStateChanged() {}
    func showReference(settings: Bool) { calls.append(settings ? "prefs" : "reference") }
    func dismissOverlay() -> Bool { false }
}

/// Engine + dispatcher + mock, driven by key codes and a fake clock.
private final class KeyboardRig {
    let defaults: UserDefaults
    let settings: RytmKeyboardSettings
    let engine: RytmKeyboardEngine
    let dispatcher: RytmActionDispatcher
    let panel = MockRytmPanel()
    var env = RytmKeyEnvironment()
    var now: TimeInterval = 100

    init(suite: String) {
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        settings = RytmKeyboardSettings(defaults: defaults)
        engine = RytmKeyboardEngine(bindings: settings.preset.bindings)
        dispatcher = RytmActionDispatcher(settings: settings, sequencer: RytmLocalSequencer(defaults: defaults))
        dispatcher.performer = panel
        dispatcher.clock = { [unowned self] in self.now }
    }
    @discardableResult func send(_ kind: RytmKeyInput.Kind, _ code: UInt16, _ mods: RytmKeyMods = [], repeating: Bool = false) -> RytmKeyResult {
        env.sequencer = dispatcher.sequencerActive; env.capture = settings.capture
        env.view = panel.currentView
        let result = engine.handle(RytmKeyInput(kind: kind, keyCode: code, mods: mods, isRepeat: repeating, time: now), env: env)
        dispatcher.perform(result.commands)
        return result
    }
    /// Press and release.
    @discardableResult func tap(_ code: UInt16, _ mods: RytmKeyMods = []) -> RytmKeyResult {
        let down = send(.down, code, mods); now += 0.05; send(.up, code, mods); now += 0.05
        return down
    }
    func shift(_ on: Bool) { send(.flags, on ? 56 : 56, on ? .shift : []) }
    func tick(_ seconds: TimeInterval) { now += seconds; dispatcher.perform(engine.tick(now: now)) }
    func reset() { panel.calls = []; panel.sent = [] }
}

func rytmKeyboardSelfTest() -> String {
    let L = RytmKeyboardLayoutManager.self, padKeys = RytmPadKeyLayout.standard.padKeys
    let space: UInt16 = 49, backtick: UInt16 = 50, backslash: UInt16 = 42, keyV: UInt16 = 9, keyZ: UInt16 = 6
    let rig = KeyboardRig(suite: "local.rytm.keyboard.selftest")
    let panel = rig.panel

    // 1. All 12 pad keys play their own pad, note on at down, note off at up, on the pad's channel.
    for (pad, code) in padKeys.enumerated() {
        rig.reset(); rig.tap(code)
        precondition(panel.calls == ["padDown \(pad)", "padUp \(pad)"], "pad key \(rytmKeyName(code)) → pad \(pad + 1)")
        precondition(panel.sent == [[0x90 | UInt8(pad), 36, 100], [0x80 | UInt8(pad), 36, 0]], "pad \(pad + 1) note on/off pair")
    }
    // 2. All 16 trig keys in the sequencer layer: local steps, never a pad.
    rig.dispatcher.perform(RytmKeyCommand(action: .toggleSequencer, phase: .down))
    precondition(rig.dispatcher.sequencerActive)
    for (key, code) in L.trigKeys.enumerated() {
        rig.reset(); rig.tap(code)
        precondition(panel.calls.isEmpty && panel.sent.isEmpty, "trig key \(rytmKeyName(code)) never plays a pad")
        precondition(rig.dispatcher.sequencer.trig(track: 0, step: key) != nil, "trig \(key + 1) on")
    }
    // Pad-only keys do nothing in the sequencer layer (exclusive layers).
    rig.reset(); precondition(!rig.tap(padKeys[8]).consumed && panel.calls.isEmpty, "pad 9 key is free in the sequencer layer")
    rig.tap(53) // Esc leaves the sequencer layer
    precondition(!rig.dispatcher.sequencerActive)

    // 3. Every pad mode keeps its own path; MUTE never sounds, SCNE sends nothing, PERF sends CC 35 then 0.
    panel.padMode = .mute; rig.reset(); rig.tap(padKeys[0])
    precondition(panel.sent == [[0xB0, 94, 127]] && !panel.sent.contains { $0[0] & 0xF0 == 0x90 }, "MUTE: CC 94, no note")
    panel.padMode = .chromatic; rig.reset(); rig.tap(padKeys[0])
    precondition(panel.sent.first == [0x9F, UInt8(panel.chromaticBase), 100] && panel.sent.count == 2, "CHRO: AUTO channel note")
    panel.padMode = .scene; rig.reset(); rig.tap(padKeys[1])
    precondition(panel.sent.isEmpty && panel.calls == ["padDown 1", "padUp 1"], "SCNE: inspect only")
    panel.padMode = .performance; rig.reset(); rig.tap(padKeys[0])
    precondition(panel.sent == [[0xBD, 35, 127], [0xBD, 35, 0]], "PERF 1: CC 35 on PERF channel, 0 on release")

    // 4. FUNC combinations (Shift held): menus, copy, tap tempo; Shift+Space stays STOP.
    panel.padMode = .play; rig.reset()
    rig.shift(true); rig.tap(keyZ)
    precondition(panel.said.contains("KIT MENU") && panel.sent.isEmpty, "FUNC + PLAY MODE = kit menu (not on hardware)")
    rig.tap(39); precondition(panel.calls == ["tap"], "FUNC + TEMPO = tap tempo")
    rig.tap(backslash); precondition(panel.said.hasPrefix("Copied") || panel.said.contains("Copy"), "FUNC + RECORD = copy")
    rig.reset(); rig.tap(space, .shift); precondition(panel.calls == ["transport stop"], "⇧Space = STOP, not FUNC + PLAY")
    // FUNC + pad in MUTE = preselect, applied on FUNC release.
    panel.padMode = .mute; rig.reset()
    rig.tap(padKeys[2], .shift); rig.tap(padKeys[3], .shift)
    precondition(!panel.calls.contains { $0.hasPrefix("mute") }, "preselect does not mute yet")
    rig.shift(false)
    precondition(panel.calls.filter { $0.hasPrefix("mute") } == ["mute 2", "mute 3"], "FUNC release commits the preselection")
    // A cancelled FUNC (focus lost) drops the preselection.
    rig.reset(); rig.shift(true); rig.tap(padKeys[4], .shift)
    rig.dispatcher.perform(rig.engine.releaseAll()); rig.dispatcher.cancelAll()
    precondition(!panel.calls.contains { $0.hasPrefix("mute") }, "cancelled FUNC applies nothing")
    rig.shift(false)

    // 5. TRK + pad selects without playing; TRK alone does nothing.
    panel.padMode = .play; rig.reset()
    rig.send(.down, backtick); rig.tap(padKeys[5]); rig.send(.up, backtick)
    precondition(panel.calls == ["select 5"] && panel.sent.isEmpty, "TRK + pad 6 selects LT silently")
    panel.editTrack = 0
    rig.now += 1

    // 6 + 13. Scene: short V = SCNE mode, long V = SCENE EDIT, never both.
    rig.reset(); rig.send(.down, keyV); rig.tick(0.2); rig.send(.up, keyV)
    precondition(panel.calls == ["mode SCNE"], "short V = SCNE")
    rig.reset(); rig.send(.down, keyV); rig.tick(0.5)
    precondition(panel.calls == ["mode SCNE hold"] && panel.padEditing, "long V = SCENE EDIT while held")
    rig.send(.up, keyV); precondition(panel.calls == ["mode SCNE hold"], "release after long press adds nothing")
    rig.reset(); rig.tap(53); precondition(panel.calls == ["mode SCNE hold"] && !panel.padEditing, "Esc leaves EDIT")

    // 7. PERF amount and latch.
    panel.padMode = .performance; rig.reset()
    rig.tap(125); rig.tap(125) // ↓ ↓ = 127 − 16
    rig.tap(padKeys[1]); precondition(panel.sent == [[0xBD, 36, 111], [0xBD, 36, 0]], "PERF 2 at amount 111")
    rig.tap(46); rig.reset() // M = latch
    rig.tap(padKeys[2]); precondition(panel.sent == [[0xBD, 37, 111]], "latched: stays on after release")
    rig.tap(padKeys[2]); precondition(panel.sent.last == [0xBD, 37, 0], "second press releases the latch")
    rig.tap(46)

    // 8. CHRO octave switching on ↑ / ↓, four-octave range kept.
    panel.padMode = .chromatic; rig.reset()
    let before = panel.chromaticBase
    rig.tap(126); precondition(panel.calls == ["chro 3"] && panel.chromaticBase == min(before + 12, RytmChromatic.highestBase), "↑ = octave up")
    for _ in 0..<10 { rig.tap(126) }
    precondition(panel.chromaticBase == RytmChromatic.highestBase, "never past the top of the 4 octaves")

    // 9. Note pairing with several pads held, and auto-repeat never retriggers.
    panel.padMode = .play; rig.reset()
    rig.send(.down, padKeys[0]); rig.send(.down, padKeys[1])
    rig.send(.down, padKeys[0], repeating: true); rig.send(.down, padKeys[0], repeating: true)
    rig.send(.up, padKeys[1]); rig.send(.up, padKeys[0])
    precondition(panel.sent.filter { $0[0] & 0xF0 == 0x90 }.count == 2 && panel.sent.filter { $0[0] & 0xF0 == 0x80 }.count == 2, "2 on, 2 off, repeats ignored")

    // 10. MIDI mapping and ranges.
    precondition(rytmPerformanceCCs == [35, 36, 37, 39, 40, 41, 42, 43, 44, 45, 46, 47], "manual C.4 (no CC 38)")
    precondition(rytmPerformanceCC(channel: 0, macro: 11, value: 300) == [0xB0, 47, 127] && rytmPerformanceCC(channel: 2, macro: 0, value: -5) == [0xB2, 35, 0])
    precondition(rytmProgramChange(channel: 15, program: 7 * 16 + 15) == [0xCF, 127] && rytmProgramChange(channel: 0, program: 999) == [0xC0, 127])
    precondition(rytmNote(channel: 1, note: 36, on: true, velocity: 0) == [0x91, 36, 1] && rytmNote(channel: 1, note: 36, on: true, velocity: 200) == [0x91, 36, 127])
    precondition(rytmNote(channel: 1, note: 36, on: true) == [0x91, 36, 100], "default velocity unchanged for existing callers")
    // Fixed velocity (N) applies to pad notes.
    rig.tap(45); precondition(rig.settings.velocity.current == 127, "N = FIX: pads send the fixed level")
    rig.tap(45); precondition(rig.settings.velocity.current == 100, "N again = the adjustable level")
    rig.reset(); rig.shift(true); rig.tap(padKeys[0], .shift); rig.shift(false)
    precondition(panel.sent.first == [0x90, 36, 127], "FUNC + pad in PLAY = fixed velocity")

    // 11. Encoders: ⌥3 selects, − / = turn, ⇧ = coarse, repeat turns again.
    rig.reset(); rig.tap(20, .option); rig.tap(24); rig.tap(24, .shift); rig.tap(27)
    rig.send(.down, 24); rig.send(.down, 24, repeating: true); rig.send(.up, 24)
    precondition(panel.calls == ["enc 2 1", "enc 2 1 coarse", "enc 2 -1", "enc 2 1", "enc 2 1"], "encoder 3 adjust")
    // Holding a trig + encoder = LOCAL p-lock, no CC.
    rig.dispatcher.perform(RytmKeyCommand(action: .toggleSequencer, phase: .down)); rig.reset()
    rig.send(.down, L.trigKeys[4]); rig.tap(24); rig.tap(24); rig.send(.up, L.trigKeys[4])
    precondition(panel.calls.isEmpty && panel.sent.isEmpty, "p-lock never becomes a CC")
    precondition(rig.dispatcher.sequencer.trig(track: 0, step: 4)?.locks["FLTR FRQ"] == 66, "local lock 64 + 2")
    precondition(rig.dispatcher.sequencer.trig(track: 0, step: 4) != nil, "used trig is not toggled off on release")

    // 12. Copy / Paste / Clear targets from context.
    rig.send(.down, L.trigKeys[4])
    precondition(rig.dispatcher.clipTarget(wide: false) == .trigs(track: 0, steps: [4]), "held trig")
    rig.tap(8, .command); rig.send(.up, L.trigKeys[4])
    precondition(rig.dispatcher.clipTarget(wide: false) == .page(track: 0, page: 0), "nothing held = page")
    precondition(rig.dispatcher.clipTarget(wide: true) == .pattern, "⌘⇧ = pattern")
    rig.send(.down, backtick); precondition(rig.dispatcher.clipTarget(wide: false) == .track(0), "TRK held = track"); rig.send(.up, backtick)
    rig.send(.down, L.trigKeys[9]); rig.tap(9, .command); rig.send(.up, L.trigKeys[9])
    precondition(rig.dispatcher.sequencer.trig(track: 0, step: 9)?.locks["FLTR FRQ"] == 66, "paste copies the lock")
    rig.tap(51, .command); precondition(rig.dispatcher.sequencer.pattern.steps[0].keys.allSatisfy { $0 >= 16 }, "⌘⌫ clears page 1")
    rig.tap(6, .command); precondition(rig.dispatcher.sequencer.trig(track: 0, step: 9) != nil, "⌘Z undoes the clear")
    rig.tap(53)
    panel.padMode = .scene
    if case .scene = rig.dispatcher.clipTarget(wide: false) {} else { preconditionFailure("SCNE target = scene") }
    precondition(!RytmClipTarget.scene(2).isLocal)
    precondition(rig.dispatcher.sequencer.paste(.scene(2)).contains("not possible"), "no fake scene paste")
    panel.padMode = .play

    // 14. Double tap: ` ` = FX track; slow taps do not.
    rig.now += 1; rig.reset()
    rig.tap(backtick); rig.tap(backtick); precondition(panel.calls == ["select FX"], "double-tap TRK = FX")
    rig.now += 1; rig.reset(); rig.tap(backtick); rig.now += 0.4; rig.tap(backtick)
    precondition(panel.calls.isEmpty, "slow taps are not a double tap")

    // 15 + 16. Chords and transport: RECORD + PLAY / STOP, RECORD alone on release, Space, ⇧Space.
    rig.now += 1; rig.reset()
    rig.send(.down, backslash); rig.tap(space); rig.tap(space); rig.send(.up, backslash)
    precondition(panel.calls == ["transport play+REC", "transport play+REC"], "REC + PLAY (again = quantize); REC release is not GRID")
    rig.reset(); rig.send(.down, backslash); rig.tap(space, .shift); rig.send(.up, backslash)
    precondition(panel.calls == ["transport stop+REC"], "REC + STOP = step")
    rig.reset(); rig.tap(backslash); precondition(panel.calls == ["transport record"], "RECORD alone = GRID on release")
    rig.reset(); rig.tap(space); precondition(panel.calls == ["transport play"])
    // One key event never fires two actions.
    for binding in rig.settings.preset.bindings where binding.layer == .global && binding.gesture == .press {
        precondition(rig.engine.handle(RytmKeyInput(kind: .down, keyCode: binding.stroke.keyCode, mods: binding.stroke.mods, time: rig.now), env: RytmKeyEnvironment()).commands.filter { $0.phase == .down }.count <= 1)
        _ = rig.engine.releaseAll(); rig.now += 1
    }

    // 17. Text entry and modals own the keyboard; capture off leaves only ⌘ shortcuts.
    rig.reset(); rig.env.textFocus = true
    precondition(!rig.tap(padKeys[0]).consumed && !rig.tap(space).consumed && panel.calls.isEmpty, "typing is never a pad")
    rig.env.textFocus = false; rig.env.modal = true
    precondition(!rig.tap(padKeys[0]).consumed && panel.calls.isEmpty, "a modal gets the keys"); rig.env.modal = false
    rig.settings.capture = false
    precondition(!rig.tap(padKeys[0]).consumed && rig.tap(40, .command).consumed && panel.calls == ["reference"], "capture off: ⌘K only")
    rig.settings.capture = true

    // 18. Conflicts: defaults are clean; Tab-as-TRK, duplicates, system keys and FUNC/Shift clashes are caught.
    let defaults = RytmKeyboardLayoutManager.defaults()
    precondition(RytmShortcutConflictDetector.conflicts(defaults).allSatisfy(\.resolved), "default map has no unresolved conflict")
    precondition(RytmShortcutConflictDetector.conflicts(RytmKeyboardLayoutManager.defaults(padLayout: .numpad)).allSatisfy(\.resolved), "numpad map too")
    func kinds(_ extra: RytmKeyBinding) -> Set<RytmShortcutConflict.Kind> { Set(RytmShortcutConflictDetector.conflicts(defaults + [extra]).filter { !$0.resolved }.map(\.kind)) }
    precondition(kinds(RytmKeyBinding(.hold(.trk), .global, 48)).contains(.external), "Tab + TotalMixHotkey")
    precondition(kinds(RytmKeyBinding(.stop, .global, 49)).contains(.collision), "Space twice")
    precondition(kinds(RytmKeyBinding(.undo, .global, 12, .command)).contains(.system), "⌘Q reserved")
    precondition(kinds(RytmKeyBinding(.clear, .function, 49)).contains(.modifier), "FUNC + PLAY vs ⇧Space")
    precondition(kinds(RytmKeyBinding(.fill, .global, 41)).contains(.heldKey), "; is RTRG")

    // 19. Disconnect / focus loss while notes and PERF are held: note offs and PERF 0 go out first.
    panel.padMode = .play; rig.reset()
    rig.send(.down, padKeys[6]); rig.send(.down, padKeys[7])
    rig.dispatcher.perform(rig.engine.releaseAll()); rig.dispatcher.cancelAll()
    precondition(panel.sent.filter { $0[0] & 0xF0 == 0x80 }.count == 2, "both notes released")
    rig.send(.up, padKeys[6]); rig.send(.up, padKeys[7])
    precondition(panel.sent.count == 4, "the late key-ups send nothing more")
    panel.padMode = .performance; rig.reset(); rig.send(.down, padKeys[0])
    rig.dispatcher.perform(rig.engine.releaseAll())
    precondition(panel.sent.last == [0xBD, 35, 0], "PERF back to 0 on cancel")
    rig.send(.up, padKeys[0]); panel.padMode = .play

    // 20. Preferences survive a restart; presets export / import; bad files change nothing.
    rig.settings.capture = false; rig.settings.velocity.level = 77
    rig.settings.update { $0.capsLockFunc = true; $0.bindings.append(RytmKeyBinding(.fill, .global, 47, .command)) }
    rig.settings.setPadLayout(.numpad)
    let restarted = RytmKeyboardSettings(defaults: rig.defaults)
    precondition(!restarted.capture && restarted.velocity.level == 77 && restarted.preset.capsLockFunc && restarted.preset.padLayout == .numpad, "restart keeps prefs")
    precondition(restarted.preset.bindings.contains { $0.actionID == "pad.1" && $0.stroke.keyCode == 83 }, "numpad pad 1 = Num 1")
    let exported = restarted.export()
    restarted.restoreDefaults(); try! restarted.importPreset(exported)
    precondition(restarted.preset == rig.settings.preset, "export → import round trip")
    let broken = String(data: exported, encoding: .utf8)!.replacingOccurrences(of: "\"pad.1\"", with: "\"pad.99\"").data(using: .utf8)!
    do { try restarted.importPreset(broken); preconditionFailure("unknown action accepted") } catch { precondition(restarted.preset == rig.settings.preset, "rejected file changes nothing") }
    precondition(RytmKeyAction.all.allSatisfy { RytmKeyAction.byID[$0.id] == $0 }, "action ids are unique and round-trip")
    rig.defaults.removePersistentDomain(forName: "local.rytm.keyboard.selftest")

    // GUIDE tab: every bound action is on the cheat sheet, families collapse, search narrows it.
    let defaultBindings = RytmKeyboardLayoutManager.defaults(padLayout: .standard)
    let guide = RytmKeyGuideView.sections(bindings: defaultBindings, query: "")
    let listed = Set(guide.flatMap { $0.rows.flatMap(\.actionIDs) }), bound = Set(defaultBindings.map(\.actionID))
    precondition(bound.isSubset(of: listed), "guide lists every bound action; missing \(bound.subtracting(listed).sorted())")
    precondition(guide.map(\.title) == ["Transport", "Pads", "Tracks", "Modes & views", "Held keys", "Navigation", "Sequencer", "Encoders", "Edit", "FUNC menus", "Save / reload", "App"], "guide sections in reference order: \(guide.map(\.title))")
    let pads = guide.first { $0.title == "Pads" }!.rows.first { $0.actionIDs.count == 12 }!
    precondition(pads.pieces.filter { if case .cap = $0 { return true } else { return false } }.count == 12 && pads.pieces.contains(.cap("F")) && pads.pieces.contains(.cap("7")), "12 pads = one row of 12 caps")
    let trigs = guide.first { $0.title == "Sequencer" }!.rows.first { $0.actionIDs.count == 16 }!
    precondition(trigs.pieces.contains(.cap("Q")) && trigs.pieces.contains(.cap("K")), "16 trigs = one row Q–I / A–K")
    precondition(guide.first { $0.title == "Transport" }!.rows.contains { $0.actionIDs == ["fill"] && $0.dimmed }, "class E rows are dimmed")
    precondition(RytmKeyGuideView.sections(bindings: defaultBindings, query: "tap tempo").flatMap(\.rows).map(\.actionIDs) == [["tapTempo"]], "search narrows the guide")
    print("PASS: Rytm keyboard guide: every bound action on the cheat sheet from the live bindings, pads / trigs / banks / encoders collapsed, class E dimmed, search filter")

    return "PASS: Rytm keyboard: 12 pads, 16 trigs, 5 pad modes, FUNC/TRK/REC/YES/NO holds, long press + double tap, note pairing, CC/PC ranges, encoders + local p-locks, context copy/paste/clear, text/modal protection, conflict matrix, cancel on disconnect, prefs persistence"
}

/// Registers this self-test from Tests/ so builds without Tests/ (the AvocadoRytm plug-in) never name it.
final class RytmKeyboardSelfTestRegistration: MonitorMachineRegistration {
    override class var entry: MonitorMachineEntry {
        MonitorMachineEntry(order: 6, selfTest: { print(rytmKeyboardSelfTest()) }, commands: [])
    }
}
