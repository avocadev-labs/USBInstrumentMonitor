import Foundation

/// Semantic actions of the Rytm keyboard control and what each one can really do on the machine (HardwareCapabilityRegistry).
/// A key, a click and a menu all end in one of these actions; the registry is the only place that says whether an action
/// reaches the Rytm, and how.

/// Keys that act while held, like the Rytm's [FUNC], [TRK], [YES], [NO], [RECORD] and [RTRG].
enum RytmHold: String, Codable, CaseIterable {
    case trk, function, yes, no, record, retrig
    var title: String {
        switch self {
        case .trk: return "TRK"
        case .function: return "FUNC"
        case .yes: return "YES"
        case .no: return "NO"
        case .record: return "RECORD"
        case .retrig: return "RTRG"
        }
    }
    /// What a short press of the hold key does when no combination used it (fired on release).
    var tapAction: RytmKeyAction? {
        switch self {
        case .record: return .recordKey
        case .yes: return .yes
        case .no: return .no
        case .trk, .function, .retrig: return nil
        }
    }
}

/// Rytm panel menus reached with [FUNC] + key (manual ch. 17, Quick Keys).
enum RytmMenu: String, Codable, CaseIterable {
    case kit, sound, track, pattern, song, saveProject, scale, clickTrack, quantize, fixedVelocity
    var title: String {
        switch self {
        case .kit: return "KIT MENU"
        case .sound: return "SOUND MENU"
        case .track: return "TRACK MENU"
        case .pattern: return "PATTERN MENU"
        case .song: return "SONG MENU"
        case .saveProject: return "SAVE PROJECT"
        case .scale: return "SCALE SETUP"
        case .clickTrack: return "CLICK TRACK"
        case .quantize: return "QUANTIZE SETUP"
        case .fixedVelocity: return "FIXED VELOCITY"
        }
    }
    /// The Rytm key combination it stands for.
    var combo: String {
        switch self {
        case .kit: return "FUNC + PLAY MODE"
        case .sound: return "FUNC + MUTE"
        case .track: return "FUNC + CHRO"
        case .pattern: return "FUNC + SCNE"
        case .song: return "FUNC + PERF"
        case .saveProject: return "FUNC + GLOBAL SETTINGS"
        case .scale: return "FUNC + PAGE"
        case .clickTrack: return "FUNC + RTRG"
        case .quantize: return "FUNC + TRIG"
        case .fixedVelocity: return "FUNC + FIX"
        }
    }
}

/// Objects [YES] / [NO] + a mode key save or reload.
enum RytmStore: String, Codable, CaseIterable {
    case kit, sound, track, pattern, song
    var title: String { rawValue.uppercased() }
    /// The mode key it is combined with on the Rytm.
    var modeKey: String { ["PLAY MODE", "MUTE", "CHRO", "SCNE", "PERF"][Self.allCases.firstIndex(of: self) ?? 0] }
}

enum RytmArrow: String, Codable, CaseIterable { case up, down, left, right }

/// Every semantic action a key can be bound to. Pads 0–11 (BD…CB), trigs 0–15 of the shown page, track 12 = FX.
enum RytmKeyAction: Hashable {
    case pad(Int), funcPad(Int), trig(Int), selectTrack(Int)
    case hold(RytmHold)
    case play, stop, recordKey, recordLive, recordStep, tapTempo, fill, cueFill, chainMode, songMode
    case padMode(RytmPadMode), padModeEdit(RytmPadMode)
    case view(RytmView)
    case yes, no, dismiss
    case arrow(RytmArrow)
    case bank(Int), pagePrevious, pageNext
    case encoderSelect(Int), encoderIncrease, encoderDecrease, encoderReset, encoderPrevious, encoderNext
    case soundPagePrevious, soundPageNext
    case copy, paste, clear, undo
    case menu(RytmMenu), save(RytmStore), reload(RytmStore)
    case velocityUp, velocityDown, fixedVelocity, perfLatch
    case accent, slide, swing, retrigTrig, retrigRate, retrigVelocity, lengthShorter, lengthLonger
    case toggleCapture, toggleSequencer, showReference, showPreferences

    /// Every action, in reference order.
    static let all: [RytmKeyAction] = {
        var list: [RytmKeyAction] = [.play, .stop, .recordKey, .recordLive, .recordStep, .tapTempo, .fill, .cueFill, .chainMode, .songMode]
        list += (0..<12).map { .pad($0) } + (0..<12).map { .funcPad($0) } + (0...12).map { .selectTrack($0) }
        list += RytmPadMode.allCases.map { .padMode($0) } + [.padModeEdit(.scene), .padModeEdit(.performance)]
        list += [.velocityUp, .velocityDown, .fixedVelocity, .perfLatch]
        list += RytmView.allCases.map { .view($0) }
        list += RytmHold.allCases.map { .hold($0) }
        list += [.yes, .no, .dismiss] + RytmArrow.allCases.map { .arrow($0) }
        list += (0..<16).map { .trig($0) } + (0..<8).map { .bank($0) } + [.pagePrevious, .pageNext]
        list += [.accent, .slide, .swing, .retrigTrig, .retrigRate, .retrigVelocity, .lengthShorter, .lengthLonger]
        list += (0..<8).map { .encoderSelect($0) } + [.encoderIncrease, .encoderDecrease, .encoderReset, .encoderPrevious, .encoderNext,
                                                    .soundPagePrevious, .soundPageNext]
        list += [.copy, .paste, .clear, .undo] + RytmMenu.allCases.map { .menu($0) }
        list += RytmStore.allCases.map { .save($0) } + RytmStore.allCases.map { .reload($0) }
        list += [.toggleCapture, .toggleSequencer, .showReference, .showPreferences]
        return list
    }()
    static let byID: [String: RytmKeyAction] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// Stable identifier for stored bindings and exported presets.
    var id: String {
        switch self {
        case .pad(let n): return "pad.\(n + 1)"
        case .funcPad(let n): return "funcPad.\(n + 1)"
        case .trig(let n): return "trig.\(n + 1)"
        case .selectTrack(let n): return n == 12 ? "track.fx" : "track.\(n + 1)"
        case .hold(let hold): return "hold.\(hold.rawValue)"
        case .padMode(let mode): return "mode.\(mode.title.lowercased())"
        case .padModeEdit(let mode): return "modeEdit.\(mode.title.lowercased())"
        case .view(let view): return "view.\(view.title.lowercased())"
        case .arrow(let arrow): return "arrow.\(arrow.rawValue)"
        case .bank(let n): return "bank.\(Character(UnicodeScalar(65 + n)!))"
        case .encoderSelect(let n): return "encoder.\(n + 1)"
        case .menu(let menu): return "menu.\(menu.rawValue)"
        case .save(let store): return "save.\(store.rawValue)"
        case .reload(let store): return "reload.\(store.rawValue)"
        default: return String(describing: self)
        }
    }

    /// Name in the reference.
    var title: String {
        switch self {
        case .pad(let n): return "Pad \(n + 1) (\(rytmPadName(n)))"
        case .funcPad(let n): return "FUNC + Pad \(n + 1) (\(rytmPadName(n)))"
        case .trig(let n): return "Trig \(n + 1)"
        case .selectTrack(let n): return n == 12 ? "Select FX track" : "TRK + Pad \(n + 1): select \(rytmPadName(n))"
        case .hold(let hold): return "\(hold.title) (hold)"
        case .play: return "Play / Pause"
        case .stop: return "Stop"
        case .recordKey: return "RECORD (grid recording)"
        case .recordLive: return "RECORD + PLAY: live recording (again: quantize)"
        case .recordStep: return "RECORD + STOP: step recording"
        case .tapTempo: return "Tap tempo (FUNC + TEMPO)"
        case .fill: return "Fill"
        case .cueFill: return "Cue fill"
        case .chainMode: return "Chain mode"
        case .songMode: return "Song mode"
        case .padMode(let mode): return "\(mode.title) pad mode"
        case .padModeEdit(let mode): return "\(mode == .scene ? "SCENE" : "PERF") EDIT (long press)"
        case .view(let view): return "\(view.title) view"
        case .yes: return "YES / confirm"
        case .no: return "NO / back"
        case .dismiss: return "Dismiss / cancel"
        case .arrow(let arrow): return "Arrow \(arrow.rawValue) (context)"
        case .bank(let n): return "Bank \(Character(UnicodeScalar(65 + n)!))"
        case .pagePrevious: return "Previous pattern page"
        case .pageNext: return "Next pattern page"
        case .encoderSelect(let n): return "Select encoder \(n + 1)"
        case .encoderIncrease: return "Encoder + (⇧ coarse)"
        case .encoderDecrease: return "Encoder − (⇧ coarse)"
        case .encoderReset: return "Encoder reset"
        case .encoderPrevious: return "Previous encoder"
        case .encoderNext: return "Next encoder"
        case .soundPagePrevious: return "Previous parameter page"
        case .soundPageNext: return "Next parameter page"
        case .copy: return "Copy (context)"
        case .paste: return "Paste (context)"
        case .clear: return "Clear (context)"
        case .undo: return "Undo (local edits)"
        case .menu(let menu): return "\(menu.title) (\(menu.combo))"
        case .save(let store): return "Save \(store.title) (YES + \(store.modeKey))"
        case .reload(let store): return "Reload \(store.title) (NO + \(store.modeKey))"
        case .velocityUp: return "Pad velocity +"
        case .velocityDown: return "Pad velocity −"
        case .fixedVelocity: return "Fixed velocity on / off"
        case .perfLatch: return "PERF latch on / off"
        case .accent: return "Trig accent"
        case .slide: return "Trig slide"
        case .swing: return "Trig swing"
        case .retrigTrig: return "Trig retrig on / off"
        case .retrigRate: return "Trig retrig rate"
        case .retrigVelocity: return "Trig retrig velocity curve"
        case .lengthShorter: return "Pattern length −16"
        case .lengthLonger: return "Pattern length +16"
        case .toggleCapture: return "Keyboard capture on / off"
        case .toggleSequencer: return "Sequencer keyboard layer on / off"
        case .showReference: return "Keyboard shortcut reference"
        case .showPreferences: return "Keyboard preferences"
        }
    }

    /// Group in the reference.
    var section: String {
        switch self {
        case .play, .stop, .recordKey, .recordLive, .recordStep, .tapTempo, .fill, .cueFill, .chainMode, .songMode: return "Transport"
        case .pad, .funcPad, .velocityUp, .velocityDown, .fixedVelocity, .perfLatch: return "Pads"
        case .selectTrack: return "Tracks"
        case .padMode, .padModeEdit, .view: return "Modes & views"
        case .hold: return "Held keys"
        case .yes, .no, .dismiss, .arrow: return "Navigation"
        case .trig, .bank, .pagePrevious, .pageNext, .accent, .slide, .swing, .retrigTrig, .retrigRate, .retrigVelocity,
             .lengthShorter, .lengthLonger: return "Sequencer"
        case .encoderSelect, .encoderIncrease, .encoderDecrease, .encoderReset, .encoderPrevious, .encoderNext,
             .soundPagePrevious, .soundPageNext: return "Encoders"
        case .copy, .paste, .clear, .undo: return "Edit"
        case .menu: return "FUNC menus"
        case .save, .reload: return "Save / reload"
        case .toggleCapture, .toggleSequencer, .showReference, .showPreferences: return "App"
        }
    }

    /// Keyboard auto-repeat re-sends this action (everything else ignores repeats, so drums never machine-gun).
    var repeats: Bool {
        switch self {
        case .encoderIncrease, .encoderDecrease, .arrow, .velocityUp, .velocityDown: return true
        default: return false
        }
    }
    /// Shift on this action means "coarse", not FUNC.
    var shiftIsCoarse: Bool {
        switch self {
        case .encoderIncrease, .encoderDecrease, .arrow: return true
        default: return false
        }
    }
}

// MARK: - HardwareCapabilityRegistry

/// How an action reaches the Rytm (section 11 of the brief).
enum RytmCapabilityClass: String, Codable, CaseIterable {
    case midi = "A", sysex = "B", app = "C", local = "D", unsupported = "E"
    var title: String {
        switch self {
        case .midi: return "A · documented MIDI"
        case .sysex: return "B · SysEx (existing code)"
        case .app: return "C · app action"
        case .local: return "D · local editor only"
        case .unsupported: return "E · not on hardware"
        }
    }
}

/// One registry entry. `hardwareTested` is true only for paths measured on a real Rytm; mock MIDI never sets it.
struct RytmCapability: Codable, Equatable {
    let kind: RytmCapabilityClass
    /// What is sent, or why nothing is, with the source (manual section or existing code).
    let evidence: String
    var hardwareTested = false
}

enum RytmCapabilityRegistry {
    /// Pad keys depend on the pad mode; each mode keeps its own path.
    static func pad(mode: RytmPadMode) -> RytmCapability {
        switch mode {
        case .play: return RytmCapability(kind: .midi, evidence: "Note on/off, note 36 on the track's MIDI channel (manual 8.6 / C.8: a track channel triggers its sound). Velocity = app pad velocity.")
        case .mute: return RytmCapability(kind: .midi, evidence: "CC 94 Track Mute (manual C.3) on the track's channel, 127 = mute, 0 = unmute. Never sends a note.")
        case .chromatic: return RytmCapability(kind: .midi, evidence: "Notes 12–59 on the AUTO channel play the active track chromatically (manual C.8).")
        case .scene: return RytmCapability(kind: .app, evidence: "Inspects the scene's locks from the kit dump (read-only SysEx request). Scene activation over MIDI: see YES in SCNE.")
        case .performance: return RytmCapability(kind: .midi, evidence: "CC 35–37, 39–47 = Performance 1–12 (manual C.4) on the PERF CHANNEL read from GLOBAL; value = PERF amount, 0 on release.")
        }
    }

    static func capability(_ action: RytmKeyAction) -> RytmCapability {
        func midi(_ text: String) -> RytmCapability { RytmCapability(kind: .midi, evidence: text) }
        func sysex(_ text: String) -> RytmCapability { RytmCapability(kind: .sysex, evidence: text) }
        func app(_ text: String) -> RytmCapability { RytmCapability(kind: .app, evidence: text) }
        func local(_ text: String) -> RytmCapability { RytmCapability(kind: .local, evidence: text) }
        func none(_ text: String) -> RytmCapability { RytmCapability(kind: .unsupported, evidence: text) }
        switch action {
        case .pad: return midi("Mode dependent: PLAY notes on track channel, MUTE CC 94, CHRO AUTO-channel notes, PERF CC 35–47, SCNE inspect only.")
        case .funcPad: return midi("MUTE: preselect, committed as CC 94 on FUNC release. PLAY: note at the fixed velocity. Other modes: like the pad.")
        case .selectTrack(let n):
            return n == 12 ? app("Shows the FX track's parameters (SOUND › FX). The Rytm's own FX selection is not remote-controllable.")
                : sysex("Settings dump write of the selected-track byte (existing RytmMixerLink.selectTrack), confirmed by read-back.")
        case .play: return midi("MIDI realtime Start / Continue (0xFA / 0xFB) with pause = Stop; needs TRANSPORT RECEIVE on the Rytm.")
        case .stop: return midi("MIDI realtime Stop (0xFC).")
        case .recordKey, .recordLive, .recordStep:
            return app("Record mode is mirrored in the app (RytmTransport.swift); the Rytm has no MIDI command for it. Play/Stop parts are MIDI realtime.")
        case .tapTempo: return app("Sets the app's MIDI clock BPM from taps (the Rytm follows only when it syncs to clock).")
        case .fill, .cueFill: return none("FILL is a panel function (YES + PAGE / PAGE hold); no MIDI or SysEx command exists.")
        case .chainMode, .songMode: return none("Chain and Song mode are panel functions; no documented MIDI command.")
        case .padMode, .padModeEdit, .view: return app("App pad mode / view, as the click does. Nothing is sent.")
        case .hold: return app("Modifier for combinations; sends nothing itself.")
        case .yes, .no, .dismiss, .arrow: return app("Contextual navigation inside the app.")
        case .trig: return local("Local step editor (not sent): no verified pattern write path exists. With a bank armed: pattern select by Program Change (A).")
        case .bank: return midi("Arms the bank; the next trig sends Program Change bank × 16 + trig on the AUTO channel (manual 14.4.1 PRG CH RECEIVE, PROG CH IN = AUTO).")
        case .pagePrevious, .pageNext, .accent, .slide, .swing, .retrigTrig, .retrigRate, .retrigVelocity, .lengthShorter, .lengthLonger:
            return local("Local step editor only; the Rytm's pattern is not changed.")
        case .encoderSelect, .encoderPrevious, .encoderNext, .soundPagePrevious, .soundPageNext: return app("Selects a SOUND knob / page.")
        case .encoderIncrease, .encoderDecrease, .encoderReset:
            return midi("CC / NRPN of the selected knob's parameter on the track channel (manual C.5–C.7, existing RytmSamplerLink). While a trig is held: local p-lock only (D).")
        case .copy, .paste, .clear: return local("Local step editor targets (trig, page, track, pattern). Scene / perf / sound targets: E, no remote copy exists.")
        case .undo: return local("Undoes local step-editor edits only; never anything already on the Rytm.")
        case .menu(let menu): return none("\(menu.combo) opens a menu on the Rytm's screen; no MIDI or SysEx command opens it.")
        case .save(let store): return none("YES + \(store.modeKey) saves on the machine; no verified remote save command.")
        case .reload(let store): return none("NO + \(store.modeKey) reloads on the machine; no verified remote reload command.")
        case .velocityUp, .velocityDown, .fixedVelocity: return app("Velocity the app sends with pad notes (keyboard and mouse).")
        case .perfLatch: return app("App-side latch: the PERF CC stays at the amount until pressed again.")
        case .toggleCapture, .toggleSequencer, .showReference, .showPreferences: return app("App setting / window.")
        }
    }
}

/// CC for performance macro 1–12 (manual C.4: CC 38 is skipped).
let rytmPerformanceCCs: [UInt8] = [35, 36, 37, 39, 40, 41, 42, 43, 44, 45, 46, 47]

/// - Parameters: channel: PERF CHANNEL 0–15; macro: 0–11; value: 0–127.
/// - Returns: the control change bytes.
func rytmPerformanceCC(channel: UInt8, macro: Int, value: Int) -> [UInt8] {
    [0xB0 | (channel & 0x0F), rytmPerformanceCCs[macro], UInt8(min(max(value, 0), 127))]
}

/// - Parameters: channel: 0–15; program: 0–127 (bank × 16 + pattern).
/// - Returns: the program change bytes.
func rytmProgramChange(channel: UInt8, program: Int) -> [UInt8] { [0xC0 | (channel & 0x0F), UInt8(min(max(program, 0), 127))] }

/// The registry as JSON, for RYTM_KEYBOARD.md and other tools (`--keyboard-capabilities`).
func rytmCapabilityMatrixJSON() -> Data {
    struct Row: Codable { let id: String; let title: String; let section: String; let capability: RytmCapability }
    var rows = RytmKeyAction.all.map { Row(id: $0.id, title: $0.title, section: $0.section, capability: RytmCapabilityRegistry.capability($0)) }
    rows += RytmPadMode.allCases.map { Row(id: "pad@\($0.title.lowercased())", title: "Pad in \($0.title)", section: "Pads", capability: RytmCapabilityRegistry.pad(mode: $0)) }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return (try? encoder.encode(rows)) ?? Data()
}
