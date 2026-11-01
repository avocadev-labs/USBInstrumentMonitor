import Foundation

/// RytmActionDispatcher: turns keyboard commands into the panel's own actions. Every hardware-facing call goes through
/// `RytmKeyboardPerformer`, which the Rytm panel implements with the same methods its mouse clicks use (RytmKeyboardHost.swift);
/// the self-test implements it with a MIDI mock. Nothing here sends MIDI by itself.

/// A SOUND knob as the keyboard sees it.
struct RytmEncoderInfo: Equatable {
    let label: String
    let value: Int?
    let range: ClosedRange<Int>
}

/// The panel side of the keyboard: one method per thing a click can do.
protocol RytmKeyboardPerformer: AnyObject {
    var padMode: RytmPadMode { get }
    var padEditing: Bool { get }
    var currentView: RytmView { get }
    /// The editing track (red pad), 0–11.
    var editTrack: Int { get }
    /// Mouse-down on a pad (by pad mode). - Parameter velocity: nil = the app pad velocity.
    func padDown(_ pad: Int, velocity: UInt8?)
    /// Mouse-up on a pad: its note off, PERF pad dark again.
    func padUp(_ pad: Int)
    func toggleMute(_ track: Int)
    /// MUTE preselection shown on the pads (FUNC held).
    func showMutePreselect(_ pads: Set<Int>)
    /// TRK + pad: edit `track` without playing it.
    func selectTrack(_ track: Int)
    func selectFXTrack()
    func padModeKey(_ mode: RytmPadMode, hold: Bool)
    func showView(_ view: RytmView)
    func transport(_ key: RytmTransportKey, recordHeld: Bool)
    func pressTapTempo()
    func shiftChromatic(steps: Int, semitone: Bool)
    /// - Returns: nil when sent, else why not.
    func sendPerformance(macro: Int, value: Int) -> String?
    /// - Returns: nil when sent, else why not.
    func programChange(_ program: Int) -> String?
    /// RTRG held + pad: repeated hits while held.
    func retrig(pad: Int, on: Bool)
    /// - Returns: status text.
    func soundPage(step: Int) -> String
    func encoderInfo(_ index: Int) -> RytmEncoderInfo?
    /// - Returns: status text (sent / not synced / why not).
    func adjustEncoder(_ index: Int, steps: Int, coarse: Bool) -> String
    func resetEncoder(_ index: Int) -> String
    func say(_ text: String)
    func sequencerChanged()
    func keyboardStateChanged()
    func showReference(settings: Bool)
    /// - Returns: true when an overlay was open and is now closed.
    func dismissOverlay() -> Bool
}

final class RytmActionDispatcher {
    weak var performer: RytmKeyboardPerformer?
    let settings: RytmKeyboardSettings
    let sequencer: RytmLocalSequencer
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private(set) var sequencerActive = false
    /// Trig keys held → true once used for a lock or attribute (then release does not toggle the trig).
    private(set) var heldTrigs: [Int: Bool] = [:]
    private(set) var mutePreselect: Set<Int> = []
    private(set) var perfAmount = 127
    private(set) var perfLatch = false
    private(set) var perfOn: Set<Int> = []
    private(set) var encoder = 0
    private(set) var armedBank: (bank: Int, time: TimeInterval)?
    static let bankArmTime: TimeInterval = 4
    private var trkHeld = false, retrigHeld = false
    private var retrigPads: Set<Int> = [], bankTrigs: Set<Int> = []
    /// Last pad pressed per mode, the Copy target in SCNE / PERF.
    private var lastPad = 0

    init(settings: RytmKeyboardSettings, sequencer: RytmLocalSequencer) {
        self.settings = settings; self.sequencer = sequencer
    }

    func perform(_ commands: [RytmKeyCommand]) { commands.forEach { perform($0) } }

    func perform(_ command: RytmKeyCommand) {
        guard let performer else { return }
        let down = command.phase == .down, active = command.phase == .down || command.phase == .repeated
        switch command.action {
        case .hold(let hold): holdChanged(hold, phase: command.phase)
        case .pad(let pad): padChanged(pad, phase: command.phase, velocity: nil)
        case .funcPad(let pad): funcPadChanged(pad, phase: command.phase)
        case .trig(let key): trigChanged(key, phase: command.phase)
        case .encoderIncrease where active, .encoderDecrease where active:
            let steps = command.action == .encoderIncrease ? 1 : -1
            adjustEncoder(steps: steps, coarse: command.shift)
        case .arrow(let arrow) where active: arrowPressed(arrow, coarse: command.shift)
        case .velocityUp where active, .velocityDown where active:
            settings.velocity.level = min(max(settings.velocity.level + (command.action == .velocityUp ? 8 : -8), 1), 127)
            performer.say("Pad velocity \(settings.velocity.level)\(settings.velocity.fixed ? " (FIX on: pads send \(settings.velocity.fixedLevel))" : "")")
        default:
            guard down else { return }
            perform(single: command)
        }
    }

    /// Forgets held state without its release meaning (focus lost, modal, disconnect): notes off, PERF back to 0.
    func cancelAll() {
        for pad in retrigPads { performer?.retrig(pad: pad, on: false) }
        retrigPads = []
        heldTrigs = [:]; bankTrigs = []
        if !mutePreselect.isEmpty { mutePreselect = []; performer?.showMutePreselect([]) }
        trkHeld = false; retrigHeld = false
    }

    // MARK: - Pads

    private func holdChanged(_ hold: RytmHold, phase: RytmKeyPhase) {
        let on = phase == .down
        switch hold {
        case .trk: trkHeld = on
        case .retrig:
            retrigHeld = on
            if !on { retrigPads.forEach { performer?.retrig(pad: $0, on: false) }; retrigPads = [] }
        case .function:
            guard !on else { return }
            // MUTE preselection is committed when FUNC is released, as on the Rytm; a cancel drops it.
            let chosen = mutePreselect
            mutePreselect = []
            performer?.showMutePreselect([])
            if phase == .up { chosen.sorted().forEach { performer?.toggleMute($0) } }
        case .yes, .no, .record: break
        }
        performer?.keyboardStateChanged()
    }

    private func padChanged(_ pad: Int, phase: RytmKeyPhase, velocity: UInt8?) {
        guard let performer else { return }
        switch phase {
        case .down:
            lastPad = pad
            if retrigHeld && performer.padMode == .play { retrigPads.insert(pad); performer.retrig(pad: pad, on: true); return }
            performer.padDown(pad, velocity: velocity)
            if performer.padMode == .performance { performancePressed(pad) }
        case .up, .cancel:
            if retrigPads.remove(pad) != nil { performer.retrig(pad: pad, on: false); return }
            performer.padUp(pad)
            if performer.padMode == .performance, !perfLatch, perfOn.remove(pad) != nil, settings.preset.perfReleaseToZero || phase == .cancel {
                report(performer.sendPerformance(macro: pad, value: 0))
            }
        case .repeated: break
        }
    }

    private func funcPadChanged(_ pad: Int, phase: RytmKeyPhase) {
        guard let performer else { return }
        switch performer.padMode {
        case .mute:
            guard phase == .down else { return }
            if mutePreselect.contains(pad) { mutePreselect.remove(pad) } else { mutePreselect.insert(pad) }
            performer.showMutePreselect(mutePreselect)
            performer.say("Mute preselect: \(mutePreselect.sorted().map { rytmPadName($0) }.joined(separator: " ")) · release FUNC (⇧) to apply")
        case .play: padChanged(pad, phase: phase, velocity: UInt8(settings.velocity.fixedLevel))
        case .chromatic, .scene, .performance: padChanged(pad, phase: phase, velocity: nil)
        }
    }

    private func performancePressed(_ pad: Int) {
        guard let performer else { return }
        if perfLatch {
            let on = !perfOn.contains(pad)
            if on { perfOn.insert(pad) } else { perfOn.remove(pad) }
            report(performer.sendPerformance(macro: pad, value: on ? perfAmount : 0), ok: "PERF \(pad + 1) latched \(on ? "at \(perfAmount)" : "off")")
        } else {
            perfOn.insert(pad)
            report(performer.sendPerformance(macro: pad, value: perfAmount), ok: "PERF \(pad + 1) at \(perfAmount)")
        }
    }

    private func report(_ problem: String?, ok: String? = nil) {
        if let problem { performer?.say(problem) } else if let ok { performer?.say(ok) }
    }

    // MARK: - Sequencer

    private func trigChanged(_ key: Int, phase: RytmKeyPhase) {
        guard let performer, sequencerActive else { return }
        let track = performer.editTrack
        switch phase {
        case .down:
            if let armed = armedBank, clock() - armed.time <= Self.bankArmTime {
                armedBank = nil; bankTrigs.insert(key)
                let program = armed.bank * 16 + key, name = "\(Character(UnicodeScalar(65 + armed.bank)!))\(String(format: "%02d", key + 1))"
                report(performer.programChange(program), ok: "Program Change \(program) sent (pattern \(name)); the Rytm switches only with PRG CH RECEIVE on.")
                return
            }
            heldTrigs[key] = false
            performer.sequencerChanged()
        case .up:
            if bankTrigs.remove(key) != nil { return }
            guard let used = heldTrigs.removeValue(forKey: key) else { return }
            if !used {
                let step = sequencer.step(forKey: key)
                sequencer.toggle(track: track, step: step)
                performer.say("\(rytmPadName(track)) step \(step + 1) \(sequencer.trig(track: track, step: step) == nil ? "off" : "on") · LOCAL editor, not sent to the Rytm")
            }
            performer.sequencerChanged()
        case .cancel:
            heldTrigs.removeValue(forKey: key); bankTrigs.remove(key)
            performer.sequencerChanged()
        case .repeated: break
        }
    }

    private var heldSteps: [Int] { heldTrigs.keys.sorted().map(sequencer.step(forKey:)) }

    /// Changes every held trig; nothing without one held.
    private func editHeldTrigs(_ what: String, _ change: (inout RytmLocalTrig) -> Void) {
        guard let performer else { return }
        guard !heldTrigs.isEmpty else { performer.say("Hold a trig key (sequencer layer) to set its \(what)."); return }
        sequencer.update(track: performer.editTrack, steps: heldSteps, change)
        for key in heldTrigs.keys { heldTrigs[key] = true }
        let first = sequencer.trig(track: performer.editTrack, steps: heldSteps)
        performer.say("\(what): \(first.map(Self.describe) ?? "") · LOCAL editor, not sent to the Rytm")
        performer.sequencerChanged()
    }

    static func describe(_ trig: RytmLocalTrig) -> String {
        var parts = ["COND \(rytmTrigConditions[trig.condition])", "µ \(trig.micro)"]
        if trig.accent { parts.append("ACC") }
        if trig.slide { parts.append("SLIDE") }
        if trig.swing { parts.append("SWING") }
        if trig.retrig { parts.append("RTRG \(rytmRetrigRates[trig.retrigRate]) VEL \(trig.retrigVelocity)") }
        parts += trig.locks.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return parts.joined(separator: " ")
    }

    private func adjustEncoder(steps: Int, coarse: Bool) {
        guard let performer else { return }
        guard sequencerActive, !heldTrigs.isEmpty else { performer.say(performer.adjustEncoder(encoder, steps: steps, coarse: coarse)); return }
        // Holding a trig: a LOCAL parameter lock. It is never replaced by a plain CC to the machine.
        guard let info = performer.encoderInfo(encoder) else { performer.say("Encoder \(encoder + 1) has no parameter on this page."); return }
        let step = steps * (coarse ? max(1, info.range.count / 16) : 1)
        editHeldTrigs("p-lock") { trig in
            let base = trig.locks[info.label] ?? info.value ?? info.range.lowerBound
            trig.locks[info.label] = min(max(base + step, info.range.lowerBound), info.range.upperBound)
        }
    }

    private func arrowPressed(_ arrow: RytmArrow, coarse: Bool) {
        guard let performer else { return }
        let sign = arrow == .up || arrow == .right ? 1 : -1
        if sequencerActive {
            guard !heldTrigs.isEmpty else {
                if arrow == .up || arrow == .down { performer.selectTrack(min(max(performer.editTrack + sign, 0), 11)) }
                else { sequencer.page += sign; performer.sequencerChanged(); performer.say("Page \(sequencer.page + 1) / \(sequencer.pattern.pages) (local editor)") }
                return
            }
            if arrow == .left || arrow == .right {
                editHeldTrigs("microtiming") { $0.micro = min(max($0.micro + sign * (coarse ? 6 : 1), -23), 23) }
            } else {
                let count = rytmTrigConditions.count
                editHeldTrigs("condition") { $0.condition = ($0.condition + sign + count) % count }
            }
            return
        }
        switch performer.padMode {
        case .chromatic: performer.shiftChromatic(steps: arrow == .up || arrow == .down ? sign * 3 : sign, semitone: arrow == .left || arrow == .right)
        case .performance where arrow == .up || arrow == .down:
            perfAmount = min(max(perfAmount + sign * (coarse ? 32 : 8), 0), 127)
            for pad in perfOn.sorted() { _ = performer.sendPerformance(macro: pad, value: perfAmount) }
            performer.say("PERF amount \(perfAmount)\(perfOn.isEmpty ? "" : " · sent to \(perfOn.sorted().map { String($0 + 1) }.joined(separator: ","))")")
        default:
            guard arrow == .left || arrow == .right else { performer.say("↑ ↓: octave in CHRO, amount in PERF, track in the sequencer layer."); return }
            let modes = RytmPadMode.allCases, next = modes[(performer.padMode.rawValue + sign + modes.count) % modes.count]
            performer.padModeKey(next, hold: false)
        }
    }

    /// Copy / Paste / Clear target from the context, never one fixed object (brief section 7).
    func clipTarget(wide: Bool) -> RytmClipTarget {
        let track = performer?.editTrack ?? 0
        if sequencerActive {
            if !heldTrigs.isEmpty { return .trigs(track: track, steps: heldSteps) }
            if wide { return .pattern }
            return trkHeld ? .track(track) : .page(track: track, page: sequencer.page)
        }
        switch performer?.padMode {
        case .scene?: return .scene(lastPad)
        case .performance?: return .performance(lastPad)
        default: return .sound(track)
        }
    }

    // MARK: - One-shot actions

    private func perform(single command: RytmKeyCommand) {
        guard let performer else { return }
        switch command.action {
        case .selectTrack(let track): track == 12 ? performer.selectFXTrack() : performer.selectTrack(track)
        case .play: performer.transport(.play, recordHeld: false)
        case .stop: performer.transport(.stop, recordHeld: false)
        case .recordKey: performer.transport(.record, recordHeld: false)
        case .recordLive: performer.transport(.play, recordHeld: true)
        case .recordStep: performer.transport(.stop, recordHeld: true)
        case .tapTempo: performer.pressTapTempo()
        case .fill, .cueFill, .chainMode, .songMode, .menu, .save, .reload:
            performer.say("\(command.action.title): \(RytmCapabilityRegistry.capability(command.action).evidence) Use the Rytm's keys.")
        case .padMode(let mode): performer.padModeKey(mode, hold: false)
        case .padModeEdit(let mode): performer.padModeKey(mode, hold: true)
        case .view(let view): performer.showView(view)
        case .yes:
            performer.say(performer.padMode == .scene
                ? "Scene activation from the Mac is not verified (CC 92's value format is undocumented): pick the scene on the Rytm. Pads here inspect scenes."
                : "YES: nothing waiting for confirmation.")
        case .no: back(leaveSequencer: false)
        case .dismiss: if !performer.dismissOverlay() { back(leaveSequencer: true) }
        case .bank(let bank):
            armedBank = (bank, clock())
            performer.say("Bank \(Character(UnicodeScalar(65 + bank)!)) armed: press a trig key within 4 s (sequencer layer, ⌘E) to send its Program Change.")
        case .pagePrevious, .pageNext:
            sequencer.page += command.action == .pageNext ? 1 : -1
            performer.sequencerChanged(); performer.say("Page \(sequencer.page + 1) / \(sequencer.pattern.pages) (local editor)")
        case .lengthShorter, .lengthLonger:
            sequencer.setLength(sequencer.pattern.length + (command.action == .lengthLonger ? 16 : -16))
            performer.sequencerChanged(); performer.say("Pattern length \(sequencer.pattern.length) (local editor)")
        case .accent: editHeldTrigs("accent") { $0.accent.toggle() }
        case .slide: editHeldTrigs("slide") { $0.slide.toggle() }
        case .swing: editHeldTrigs("swing") { $0.swing.toggle() }
        case .retrigTrig: editHeldTrigs("retrig") { $0.retrig.toggle() }
        case .retrigRate: editHeldTrigs("retrig rate") { $0.retrig = true; $0.retrigRate = ($0.retrigRate + 1) % rytmRetrigRates.count }
        case .retrigVelocity: editHeldTrigs("retrig velocity") { $0.retrig = true; $0.retrigVelocity = $0.retrigVelocity >= 96 ? -128 : $0.retrigVelocity + 32 }
        case .encoderSelect(let index): encoder = index; describeEncoder()
        case .encoderPrevious, .encoderNext: encoder = (encoder + (command.action == .encoderNext ? 1 : 7)) % 8; describeEncoder()
        case .encoderReset:
            if sequencerActive, !heldTrigs.isEmpty, let info = performer.encoderInfo(encoder) {
                editHeldTrigs("p-lock removed") { $0.locks[info.label] = nil }
            } else { performer.say(performer.resetEncoder(encoder)) }
        case .soundPagePrevious, .soundPageNext: performer.say(performer.soundPage(step: command.action == .soundPageNext ? 1 : -1))
        case .copy, .paste, .clear:
            // ⌘⇧ widens to the pattern; FUNC + RECORD (Shift as FUNC) does not.
            let target = clipTarget(wide: command.shift && command.layer == .global)
            // Trigs held as the target are used: releasing them must not toggle them.
            for key in heldTrigs.keys { heldTrigs[key] = true }
            switch command.action {
            case .copy: performer.say(sequencer.copy(target))
            case .paste: performer.say(sequencer.paste(target))
            default: performer.say(sequencer.clear(target))
            }
            performer.sequencerChanged()
        case .undo:
            performer.say(sequencer.undo() ? "Undone (local editor)." : "Nothing to undo. Undo never reverses what the Rytm already received.")
            performer.sequencerChanged()
        case .fixedVelocity:
            settings.velocity.fixed.toggle()
            performer.say("Fixed velocity \(settings.velocity.fixed ? "ON (\(settings.velocity.fixedLevel))" : "OFF (pads send \(settings.velocity.level))")")
        case .perfLatch:
            perfLatch.toggle()
            if !perfLatch { for pad in perfOn.sorted() { _ = performer.sendPerformance(macro: pad, value: 0) }; perfOn = [] }
            performer.say("PERF latch \(perfLatch ? "ON: a pad press holds its macro until pressed again" : "OFF: macros return to 0 on release")")
            performer.keyboardStateChanged()
        case .toggleCapture:
            settings.capture.toggle()
            if !settings.capture { sequencerActive = false; heldTrigs = [:] }
            performer.say("Keyboard capture \(settings.capture ? "ON: pads, FUNC and holds follow the keyboard" : "OFF: only ⌘ shortcuts")")
            performer.keyboardStateChanged()
        case .toggleSequencer:
            sequencerActive.toggle(); heldTrigs = [:]
            if sequencerActive && !settings.capture { settings.capture = true }
            if sequencerActive && performer.currentView != .pads { performer.showView(.pads) }
            performer.say(sequencerActive ? "SEQUENCER layer: Q–I / A–K = trigs 1–16 of \(rytmPadName(performer.editTrack)). LOCAL editor, not sent to the Rytm." : "Pad keys back (sequencer layer off).")
            performer.keyboardStateChanged(); performer.sequencerChanged()
        case .showReference: performer.showReference(settings: false)
        case .showPreferences: performer.showReference(settings: true)
        default: break
        }
    }

    private func describeEncoder() {
        guard let performer else { return }
        let info = performer.encoderInfo(encoder)
        performer.say("Encoder \(encoder + 1): \(info.map { "\($0.label) = \($0.value.map(String.init) ?? "--")" } ?? "no parameter on this page")")
    }

    /// NO / Esc: leave EDIT, drop a preselection or held state; Esc also leaves the sequencer layer.
    private func back(leaveSequencer: Bool) {
        guard let performer else { return }
        if performer.padEditing { performer.padModeKey(performer.padMode, hold: true); return }
        if !mutePreselect.isEmpty { mutePreselect = []; performer.showMutePreselect([]); performer.say("Mute preselect cleared."); return }
        if armedBank != nil { armedBank = nil; performer.say("Bank disarmed."); return }
        if leaveSequencer && sequencerActive {
            sequencerActive = false; heldTrigs = [:]
            performer.say("Pad keys back (sequencer layer off)."); performer.keyboardStateChanged(); performer.sequencerChanged()
            return
        }
        performer.say(leaveSequencer ? "Nothing to cancel." : "NO: nothing to go back from.")
    }
}

extension RytmLocalSequencer {
    /// The first of several held trigs, for the status line.
    func trig(track: Int, steps: [Int]) -> RytmLocalTrig? { steps.first.flatMap { trig(track: track, step: $0) } }
}
