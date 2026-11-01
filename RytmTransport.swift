import Cocoa

/// Analog Rytm MKII transport and record keys, after the OS 1.74 manual (§11.1.2 PLAY/STOP, §11.3.2–11.3.4 GRID, LIVE
/// and STEP RECORDING). The Rytm has no MIDI command to enter or report a record mode (Appendix C lists none), so the
/// record mode here mirrors the machine: REC on the Mac lights the key, the machine records only when it is in that mode too.

/// Sequencer playback as the panel knows it.
enum RytmTransportPhase: Equatable { case unknown, stopped, playing, paused }

/// Record mode of the Rytm sequencer.
enum RytmRecordMode: Equatable {
    case off
    /// [RECORD]: trigs placed with the [TRIG] keys; does not start playback.
    case grid
    /// [RECORD] + [PLAY]: pads and knob turns recorded while the sequencer plays; [RECORD] + double [PLAY] toggles quantize.
    case live(quantized: Bool)
    /// [RECORD] + [STOP]: each pad press fills the active step and advances.
    case step

    /// Screen and status name; nil when off.
    var label: String? {
        switch self {
        case .off: return nil
        case .grid: return "GRID REC"
        case .live(let quantized): return quantized ? "LIVE REC Q" : "LIVE REC"
        case .step: return "STEP REC"
        }
    }
}

/// The three transport keys of the MKII, left to right.
enum RytmTransportKey { case record, play, stop }

/// Realtime message a key press sends.
enum RytmTransportSend: Equatable { case start, pause, resume, stop }

/// Playback phase from the shared transport state.
/// - Parameter state: sent or received Start / Continue / Stop, plus a pause sent from the panel.
/// - Returns: the phase; a pause by the machine's own PLAY key arrives as a plain Stop and shows as stopped.
func rytmTransportPhase(_ state: TransportState?) -> RytmTransportPhase {
    guard let playing = state?.playing else { return .unknown }
    return playing ? .playing : state?.paused == true ? .paused : .stopped
}

/// What one key press does on the machine.
/// - Parameters:
///   - key: the key pressed.
///   - recordHeld: [RECORD] is held (⌥ on the Mac), for the [RECORD] + [PLAY] / [RECORD] + [STOP] combinations.
///   - phase: playback before the press.
///   - record: record mode before the press.
/// - Returns: the record mode after the press and the message to send, if any.
func rytmTransportPress(_ key: RytmTransportKey, recordHeld: Bool, phase: RytmTransportPhase,
                        record: RytmRecordMode) -> (record: RytmRecordMode, send: RytmTransportSend?) {
    let startOrResume: RytmTransportSend? = phase == .playing ? nil : phase == .paused ? .resume : .start
    switch key {
    case .record:
        // LIVE → [RECORD] = GRID (§11.3.3); otherwise the key toggles GRID.
        switch record {
        case .off: return (.grid, nil)
        case .live: return (.grid, nil)
        case .grid, .step: return (.off, nil)
        }
    case .play where recordHeld:
        if case .live(let quantized) = record { return (.live(quantized: !quantized), nil) }
        return (.live(quantized: false), startOrResume)
    case .play:
        // [PLAY] in LIVE leaves the mode and keeps playing; otherwise it plays, pauses or resumes.
        if case .live = record { return (.off, nil) }
        return (record, phase == .playing ? .pause : startOrResume)
    case .stop where recordHeld:
        return (.step, nil)
    case .stop:
        if case .live = record { return (.off, .stop) }
        return (record, .stop)
    }
}

/// LIVE recording only lasts while the sequencer plays: a Stop from either side ends it (§11.3.3).
/// - Parameters: record: the mode so far; phase: playback now.
/// - Returns: the mode to keep.
func rytmRecordAfter(_ record: RytmRecordMode, phase: RytmTransportPhase) -> RytmRecordMode {
    if case .live = record, phase == .stopped || phase == .paused { return .off }
    return record
}

/// Which transport LEDs are on at `time`.
struct RytmTransportLights: Equatable { var record: Bool; var play: Bool; var stop: Bool }

/// LEDs of the MKII transport keys: STOP white while stopped, PLAY green while playing, RECORD red solid in GRID,
/// flashing in LIVE and double-blinking in STEP (manual §11.3). PLAY blinking while paused is NOT in the manual (unverified).
/// - Parameters:
///   - phase: playback; nothing is lit while it is unknown, like the other panels.
///   - record: record mode.
///   - time: seconds, for the blink patterns.
/// - Returns: the three LED states.
func rytmTransportLights(phase: RytmTransportPhase, record: RytmRecordMode, time: Double) -> RytmTransportLights {
    let beat = time.truncatingRemainder(dividingBy: 1)
    let recordLit: Bool
    switch record {
    case .off: recordLit = false
    case .grid: recordLit = true
    case .live: recordLit = beat.truncatingRemainder(dividingBy: 0.5) < 0.25
    case .step: recordLit = beat < 0.1 || (beat >= 0.2 && beat < 0.3)
    }
    let playLit = phase == .playing || (phase == .paused && beat < 0.5)
    return RytmTransportLights(record: recordLit, play: playLit, stop: phase == .stopped)
}

extension LaneControls {
    /// REC key of the Rytm panel, left of PLAY like on the machine; runs once from `adoptRytmLook`.
    func buildRytmRecordKey(in view: NSView) {
        let cell = OctaKeyCell(); cell.symbolName = "circle.fill"; cell.fontSize = 15; cell.lightColor = ledRecRed
        cell.art = RytmButtonArt.named("record", legend: true)
        applyOctaCell(transportRecord, cell)
        transportRecord.title = "Rec"; transportRecord.tag = 3
        transportRecord.target = self; transportRecord.action = #selector(sendTransport(_:))
        transportRecord.toolTip = "RECORD = GRID REC. ⌥-click PLAY = RECORD + PLAY (LIVE REC, again toggles quantize); ⌥-click STOP = RECORD + STOP (STEP REC). The Rytm has no MIDI command for record mode: press the same keys on the machine."
        transportPlay.toolTip = "PLAY: play, pause while playing, resume while paused; in LIVE REC it leaves recording and keeps playing."
        transportStop.toolTip = "STOP: stops playback and LIVE REC."
        transportContinue.isHidden = true
        view.addSubview(transportRecord)
    }

    /// A Rytm transport key, handled like the machine's key (`rytmTransportPress`).
    /// - Parameters: tag: 0 Play, 2 Stop, 3 Record; recordHeld: ⌥ stands for holding [RECORD].
    func rytmTransportPressed(tag: Int, recordHeld: Bool) {
        let key: RytmTransportKey = tag == 3 ? .record : tag == 2 ? .stop : .play
        let result = rytmTransportPress(key, recordHeld: recordHeld, phase: rytmTransportPhase(transport?.snapshot().0), record: rytmRecord)
        let modeChanged = result.record != rytmRecord
        rytmRecord = result.record
        if let send = result.send {
            let sent: Bool?
            switch send {
            case .start: sent = transport?.play()
            case .pause: sent = transport?.pause()
            case .resume: sent = transport?.resume()
            case .stop: sent = transport?.stop()
            }
            if sent == true { followMachine(playing: send == .start || send == .resume) }
            else { status.stringValue = "No MIDI destination. Check USB and transport receive on the machine."; return }
        }
        if modeChanged {
            status.stringValue = rytmRecord.label.map { "\($0): set it on the Rytm too (no MIDI command for record mode)." } ?? "Record off."
        }
    }

    /// From the transport poll: ends LIVE on a stop and lights REC / PLAY / STOP.
    /// - Parameters: state: shared transport state; present: the Rytm MIDI destination exists.
    func updateRytmTransport(state: TransportState, present: Bool) {
        let phase = rytmTransportPhase(state)
        rytmKeyboard?.devicePresence(present)
        rytmRecord = present ? rytmRecordAfter(rytmRecord, phase: phase) : .off
        let lights = rytmTransportLights(phase: phase, record: rytmRecord, time: ProcessInfo.processInfo.systemUptime)
        setOctaLit(transportRecord, lights.record)
        setOctaLit(transportPlay, lights.play)
        setOctaLit(transportStop, lights.stop)
        transportRecord.isEnabled = present
    }
}
