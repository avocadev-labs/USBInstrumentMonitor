import Cocoa
import CoreMIDI

/// Registers the Rytm and Sidecar self-tests and command-line tools with the shared app.
final class RytmMachineRegistration: MonitorMachineRegistration {
    override class var entry: MonitorMachineEntry {
        MonitorMachineEntry(order: 3, selfTest: rytmMachineSelfTest, commands: [
            MachineCommand(flag: "--render-rytm", argumentCount: 1) { rytmRenderSnapshots(to: URL(fileURLWithPath: $0[0])) },
            MachineCommand(flag: "--render-sidecar-status", argumentCount: 2) { sidecarStatusRender(host: $0[0], to: URL(fileURLWithPath: $0[1])) },
            MachineCommand(flag: "--render-sidecar-storage", argumentCount: 2) { sidecarStorageRender(host: $0[0], to: URL(fileURLWithPath: $0[1])) },
            MachineCommand(flag: "--render-sidecar-files", argumentCount: 2) { sidecarFilesRender(host: $0[0], to: URL(fileURLWithPath: $0[1])) },
            MachineCommand(flag: "--keyboard-capabilities", argumentCount: 1) { try? rytmCapabilityMatrixJSON().write(to: URL(fileURLWithPath: $0[0])) },
            MachineCommand(flag: "--rytm-sections-spec", argumentCount: 1) { try? rytmWriteSectionControllerSpec(to: URL(fileURLWithPath: $0[0])) },
            MachineCommand(flag: "--keyboard-reference", argumentCount: 0) { _ in print(rytmKeyboardReferenceMarkdown()) }
        ], machine: "rytm", makeLane: { RytmLaneState(lane: $0) }, shortName: "RYTM", title: "Analog Rytm MKII",
           liveHardware: "analogRytm", usbDevices: [USBDeviceID(vendor: 0x1935, product: 0x0b48)],
           // CUE is locked on, so listen/stop on the logo would do nothing: the click opens the panel instead.
           primaryClick: PrimaryClick(hint: "click to open or close the panel") { $0.logoClicked(machine: "rytm") },
           willLoad: { _ in SidecarWatch.shared.start() },
           didStart: { rows in
            if CommandLine.arguments.contains("--show-mixer") { rows.first?.openMixer() }
            if CommandLine.arguments.contains("--show-recorder") { rows.first?.showRytmView(.recorder) }
        })
    }
}

/// Rytm and Sidecar self-tests that used to run inline in MonitorMain.swift.
private func rytmMachineSelfTest() {
    var parser = MIDIControlParser()
    let stream: [UInt8] = [0xF8, 0xB2, 94, 127, 0xF8, 94, 0, 0xF0, 1, 94, 0xF7, 94, 5, 0x90, 60, 100, 0xB0, 95, 10]
    var controls: [[UInt8]] = []
    for byte in stream { if let event = parser.receive(byte) { controls.append([event.channel, event.controller, event.value]) } }
    precondition(controls == [[2, 94, 127], [2, 94, 0], [0, 95, 10]], "CC parser: running status, clock and SysEx bytes")
    let rytm = channelChoices(device: "rytm", count: 12, mono: false)
    precondition(rytm.count == 11 && rytm[0].name == "Main Out" && !rytm[0].mono)
    precondition(rytm[1].name == "BD" && rytm[1].index == 2 && rytm[1].mono)
    precondition(rytm[8].name == "CY/CB" && rytm[8].index == 9 && rytm[8].mono)
    precondition(rytm[9].index == 10 && rytm[10].index == 11)
    precondition(channelChoices(device: "rytm", count: 2, mono: false).count == 1)
    precondition((0..<12).map(rytmTrackChannel) == [2, 3, 4, 4, 5, 6, 7, 7, 8, 8, 9, 9], "pads map to the Rytm's USB voice channels")
    let muteLink = RytmMixerLink()
    muteLink.channels = [UInt8](0..<12) + [255]
    var notified = 0; muteLink.changed = { notified += 1 }
    muteLink.applyMachineMute(channel: 3, muted: true)
    precondition(muteLink.muted[3] && !muteLink.muted[2] && notified == 1, "CC 94 on channel 4 mutes CP only")
    muteLink.applyMachineMute(channel: 15, muted: true); precondition(notified == 1, "unassigned channel is ignored")
    precondition(rytmMuteLegend(globalReady: true, settingsReady: true, muteDest: 0, paramOutput: 1).contains("MUTE DEST"))
    precondition(rytmMuteLegend(globalReady: true, settingsReady: true, muteDest: 1, paramOutput: 0).contains("PARAM OUTPUT"))
    precondition(rytmMuteLegend(globalReady: true, settingsReady: true, muteDest: 1, paramOutput: 1).contains("green LED"))
    let pads = rytmPadLayout()
    precondition(pads.count == 12 && pads[0].minX == 0 && pads[0].minY == 0 && pads[8].minY > pads[4].minY && pads[4].minY > pads[0].minY, "BD bottom-left, CH row on top")
    precondition(pads.allSatisfy { $0.maxX <= RytmMetrics.monitorX - 16 && $0.maxY <= RytmMetrics.gridHeight }, "pads fit left of the Monitor column")
    for (a, first) in pads.enumerated() { for second in pads[(a + 1)...] { precondition(!first.intersects(second), "pads never overlap") } }
    precondition(rytmPadNote(channel: 3, on: true) == [0x93, 36, 100] && rytmPadNote(channel: 3, on: false) == [0x83, 36, 0], "pad = note 36 (default pitch) on the track channel")
    var noteParser = MIDIControlParser(kind: 0x90)
    var notes: [[UInt8]] = []
    for byte: UInt8 in [0xF8, 0x91, 60, 100, 0xB1, 94, 127, 0x92, 36, 90, 37, 0] {
        if let event = noteParser.receive(byte) { notes.append([event.channel, event.controller, event.value]) }
    }
    precondition(notes == [[1, 60, 100], [2, 36, 90], [2, 37, 0]], "note-on parser: clock skipped, CC ignored, running status")
    print("PASS: Rytm pads: 4 × 3 machine layout, C4 note per track channel, incoming note-on parsing")
    var gate = RytmNoteGate()
    var sent: [[UInt8]] = [gate.press(pad: 0, channel: 0, note: 36)]
    let first = gate.tap(channel: 1, note: 36), second = gate.tap(channel: 1, note: 36)
    sent += [first.bytes, second.bytes]
    precondition(gate.noteOff(channel: 1, note: 36, hit: first.hit) == nil, "a re-hit within the tap length is not cut by the earlier note off")
    precondition(gate.noteOff(channel: 1, note: 36, hit: second.hit) == [0x81, 36, 0], "the latest hit still gets its note off")
    precondition(gate.release(pad: 0) == [0x80, 36, 0] && gate.release(pad: 0) == nil, "pad = gate: note off on release, once")
    sent.append(gate.press(pad: 2, channel: 2, note: 36))
    _ = gate.tap(channel: 2, note: 36)
    precondition(gate.release(pad: 2) == nil, "a held pad's release never cuts a newer hit of the same note")
    sent.append(gate.press(pad: 3, channel: 9, note: 48)); sent.append(gate.press(pad: 4, channel: 9, note: 50))
    precondition(gate.release(pad: 3) == [0x89, 48, 0] && gate.release(pad: 4) == [0x89, 50, 0], "chromatic notes on one channel release independently")
    precondition(sent.allSatisfy { $0.count == 3 && $0[0] & 0xF0 == 0x90 && $0[2] == 100 }, "auditions send only note on, velocity 100")
    precondition(!sent.joined().contains { [UInt8(0xF8), 0xFA, 0xFB, 0xFC].contains($0) }, "auditioning never sends Clock, Start, Continue or Stop")
    print("PASS: Rytm audition gate: press/release like the hardware pad, fast re-hits not cut, notes only (no Start / Continue / Clock)")
    precondition(rytmMuteLegend(globalReady: false, settingsReady: false, muteDest: 255, paramOutput: 255) == "Tracks")
    precondition(cueAlwaysOnMachines == ["rytm"], "only the Rytm has CUE locked on")
    precondition(cueAlwaysOnMachines.allSatisfy { MonitorMachineRegistration.entry(for: $0)?.primaryClick != nil },
                 "a logo whose CUE is locked on must open something: listen/stop is ignored there")
    precondition(!clickJustClosedPanel(closedAt: nil, now: 10) && !clickJustClosedPanel(closedAt: 5, now: 10), "a click on a closed panel opens it")
    precondition(clickJustClosedPanel(closedAt: 9.9, now: 10), "the click that closed the panel does not reopen it")
    print("PASS: Rytm left-click opens the panel, and closes an open one")
    print("PASS: Rytm mute feedback: CC 94 parsing, pad channel map, legend; no hardware messages sent")
    // Selected track from the settings dump (@0x06): a change on the machine is reported once, the same value never again.
    func settingsDump(track: UInt8) -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: Int(AR_SETTINGS_SZ)); raw[3] = 3
        raw[RytmSettingsOffset.selectedTrack] = track; raw[RytmSettingsOffset.selectedTrackCopy] = track
        var meta = ar_sysex_meta_t(); meta.obj_type = sU8(AR_TYPE_SETTINGS.rawValue)
        return encodeRytmDump(raw, meta: meta, with: ar_settings_raw_to_syx)!
    }
    let trackLink = RytmMixerLink()
    var followed: [Int] = []; trackLink.machineTrackChanged = { followed.append($0) }
    for track: UInt8 in [0, 0, 4, 4, 200] { trackLink.decode(settingsDump(track: track)) }
    precondition(followed == [0, 4] && trackLink.machineTrack == 4, "machine track: reported on change only, out-of-range ignored")
    precondition(!trackLink.selectTrack(7) && trackLink.trackSync == nil, "no track write without a connected Rytm")
    print("PASS: Rytm track sync: machine selection read from settings @0x06, reported once per change; no write while disconnected")
    var press = rytmTransportPress(.record, recordHeld: false, phase: .stopped, record: .off)
    precondition(press.record == .grid && press.send == nil, "RECORD = GRID REC, no playback")
    press = rytmTransportPress(.play, recordHeld: true, phase: .stopped, record: .grid)
    precondition(press.record == .live(quantized: false) && press.send == .start, "RECORD + PLAY starts LIVE REC and the sequencer")
    press = rytmTransportPress(.play, recordHeld: true, phase: .playing, record: press.record)
    precondition(press.record == .live(quantized: true) && press.send == nil, "RECORD + PLAY again toggles quantize")
    precondition(rytmTransportPress(.play, recordHeld: false, phase: .playing, record: .live(quantized: true)) == (.off, nil), "PLAY leaves LIVE, keeps playing")
    precondition(rytmTransportPress(.record, recordHeld: false, phase: .playing, record: .live(quantized: false)).record == .grid, "RECORD in LIVE = GRID")
    precondition(rytmTransportPress(.stop, recordHeld: false, phase: .playing, record: .live(quantized: false)) == (.off, .stop), "STOP ends LIVE and playback")
    precondition(rytmTransportPress(.stop, recordHeld: true, phase: .stopped, record: .off) == (.step, nil), "RECORD + STOP = STEP REC")
    precondition(rytmTransportPress(.play, recordHeld: false, phase: .playing, record: .grid) == (.grid, .pause), "PLAY while playing pauses")
    precondition(rytmTransportPress(.play, recordHeld: false, phase: .paused, record: .off) == (.off, .resume), "PLAY while paused resumes")
    precondition(rytmTransportPress(.stop, recordHeld: false, phase: .paused, record: .grid) == (.grid, .stop), "STOP from pause stops, GRID stays")
    precondition(rytmRecordAfter(.live(quantized: false), phase: .stopped) == .off && rytmRecordAfter(.grid, phase: .stopped) == .grid, "a Stop ends only LIVE")
    var pausedState = TransportState(); pausedState.playing = false; pausedState.paused = true
    precondition(rytmTransportPhase(pausedState) == .paused && rytmTransportPhase(nil) == .unknown)
    pausedState.receive(0xFB, time: 0); precondition(rytmTransportPhase(pausedState) == .playing, "Continue clears the pause")
    let stopped = rytmTransportLights(phase: .stopped, record: .off, time: 0)
    precondition(stopped == RytmTransportLights(record: false, play: false, stop: true), "STOPPED: STOP white only")
    precondition(rytmTransportLights(phase: .playing, record: .off, time: 0) == RytmTransportLights(record: false, play: true, stop: false), "PLAYING: PLAY green only")
    precondition(rytmTransportLights(phase: .stopped, record: .grid, time: 0.7).record, "GRID: RECORD solid")
    precondition(rytmTransportLights(phase: .playing, record: .live(quantized: false), time: 0.1).record
                 && !rytmTransportLights(phase: .playing, record: .live(quantized: false), time: 0.3).record, "LIVE: RECORD flashes")
    let step = [0.05, 0.15, 0.25, 0.6].map { rytmTransportLights(phase: .stopped, record: .step, time: $0).record }
    precondition(step == [true, false, true, false], "STEP: RECORD double-blinks")
    precondition(!rytmTransportLights(phase: .paused, record: .off, time: 0).stop, "PAUSED is not STOP")
    print("PASS: Rytm transport: GRID / LIVE (+quantize) / STEP record keys per manual §11.3, pause ≠ stop, LED patterns")
    print("PASS: Rytm hardware channel mapping, mono voices and stereo Main Mix")
    print(rytmFinishSelfTest())
    print(rytmButtonArtSelfTest())
    print(rytmPerformanceSelfTest())
    rytmRecorderSelfTest()
    print(rytmInPanelSelfTest())
    print(sidecarSelfTest())
    print(sidecarStatusPageSelfTest())
    print(sidecarAlertSelfTest())
    print(sidecarSendSelfTest())
    print(sidecarWebPageSelfTest())
    print(sidecarStorageSelfTest())
    print(sidecarFilesSelfTest())
    print(rytmPowerSelfTest())
    print(rytmSamplerSelfTest())
    print(rytmFXSelfTest())
    print(rytmTrigSelfTest())
    print(rytmSectionsSelfTest())
    print(rytmMacroSelfTest())
    print(rytmPadEditSelfTest())
    print(rytmDriveSelfTest())
    print("PASS: Rytm recorder: Main + 8 voices + inputs channel map, REC_RYTM_NN takes never overwritten, 24-bit aligned stems read back")
}
