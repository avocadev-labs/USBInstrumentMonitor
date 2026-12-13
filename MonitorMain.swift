import Cocoa
import AVFoundation
import CoreMedia
import AudioToolbox
import CoreMIDI
import CoreAudio

// Entry point of the monitor app (copied to main.swift by build.sh): command-line tools, the self-test, or the menu-bar app.
if let index = CommandLine.arguments.firstIndex(of: "--render-rytm"), CommandLine.arguments.count > index + 1 {
    rytmRenderSnapshots(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
} else if let index = CommandLine.arguments.firstIndex(of: "--render-deluge"), CommandLine.arguments.count > index + 1 {
    delugeRenderInstrument(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
} else if let index = CommandLine.arguments.firstIndex(of: "--render-sidecar-status"), CommandLine.arguments.count > index + 2 {
    sidecarStatusRender(host: CommandLine.arguments[index + 1], to: URL(fileURLWithPath: CommandLine.arguments[index + 2]))
} else if let index = CommandLine.arguments.firstIndex(of: "--render-sidecar-storage"), CommandLine.arguments.count > index + 2 {
    sidecarStorageRender(host: CommandLine.arguments[index + 1], to: URL(fileURLWithPath: CommandLine.arguments[index + 2]))
} else if let index = CommandLine.arguments.firstIndex(of: "--render-sidecar-files"), CommandLine.arguments.count > index + 2 {
    sidecarFilesRender(host: CommandLine.arguments[index + 1], to: URL(fileURLWithPath: CommandLine.arguments[index + 2]))
} else if let index = CommandLine.arguments.firstIndex(of: "--keyboard-capabilities"), CommandLine.arguments.count > index + 1 {
    try? rytmCapabilityMatrixJSON().write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
} else if let index = CommandLine.arguments.firstIndex(of: "--rytm-sections-spec"), CommandLine.arguments.count > index + 1 {
    try? rytmWriteSectionControllerSpec(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
} else if CommandLine.arguments.contains("--keyboard-reference") {
    print(rytmKeyboardReferenceMarkdown())
} else if CommandLine.arguments.contains("--octa-loopback-test") {
    let lines = octaMIDILoopbackTest()
    lines.forEach { print($0) }
    exit(lines.allSatisfy { $0.hasPrefix("PASS") } ? 0 : 1)
} else if CommandLine.arguments.contains("--self-test") {
    testOctaBAMIdentification()
    let (l, r) = selectPair((0..<40).map(Float.init), channels: 20, pair: 8)
    precondition(l == [16, 36] && r == [17, 37], "Octatrack MAIN channel selection failed")
    let (sl, sr) = selectPair([1, 2, 3, 4], channels: 2, pair: 0)
    precondition(sl == [1, 3] && sr == [2, 4], "Stereo selection failed")
    let (ml, mr) = selectPair([1, 2], channels: 1, pair: 0)
    precondition(ml == [1, 2] && mr == ml, "Mono selection failed")
    precondition(selectPair([1, 2], channels: 2, pair: 2).0.isEmpty)
    let multichannel = (0..<16).map(Float.init)
    for channel in 0..<8 {
        let (l, r) = selectPair(multichannel, channels: 8, pair: channel, mono: true)
        precondition(l == [Float(channel), Float(channel + 8)] && r == l, "8-channel mono routing failed")
    }
    for pair in 0..<4 {
        let (l, r) = selectPair(multichannel, channels: 8, pair: pair)
        precondition(l == [Float(pair * 2), Float(pair * 2 + 8)] && r == [Float(pair * 2 + 1), Float(pair * 2 + 9)], "8-channel stereo routing failed")
    }
    let octa = channelChoices(device: "octa", count: 20, mono: false)
    precondition(octa.count == 30, "ten pairs × (stereo, L, R)")
    for pair in 0..<10 {
        let (stereo, left, right) = (octa[pair * 3], octa[pair * 3 + 1], octa[pair * 3 + 2])
        precondition(!stereo.mono && stereo.index == pair && stereo.pair == pair, "pair \(pair + 1) stereo")
        precondition(left.mono && left.index == pair * 2 && left.pair == pair, "pair \(pair + 1) left mono")
        precondition(right.mono && right.index == pair * 2 + 1 && right.pair == pair, "pair \(pair + 1) right mono never crosses into the next pair")
    }
    precondition(octa[0].name == "T1 · 1–2" && octa[1].name == "T1 L · 1" && octa[2].name == "T1 R · 2")
    precondition(octa[24].name == "Main · 17–18" && octa[24].index == 8 && octa[27].name == "Cue · 19–20" && octa[27].index == 9)
    precondition(channelChoices(device: "octa", count: 20, mono: true).count == 30, "the Stereo/Mono switch does not apply to the Octatrack")
    let masterStereo = channelChoices(device: "octa", count: 20, mono: false, track8Master: true, cueStudio: true)
    precondition(masterStereo[21].name == "Master · 15–16" && masterStereo[21].index == 7)
    precondition(masterStereo[22].name == "Master L · 15" && masterStereo[23].name == "Master R · 16")
    precondition(masterStereo[27].name == "Cue S · 19–20" && masterStereo[27].index == 9)
    precondition(channelChoices(device: "octa", count: 8, mono: false).count == 12, "a non-octabam layout still offers pair / L / R")
    precondition(toggleOctaMono(current: nil, single: octa[1], choice: octa[2]) == [0, 1], "Shift-click T1 R while T1 L plays: both mono channels")
    precondition(toggleOctaMono(current: nil, single: octa[0], choice: octa[2]) == [0], "Shift-click T1 R off the 1–2 pair: only T1 L is left")
    precondition(toggleOctaMono(current: nil, single: octa[0], choice: octa[4]) == [0, 1, 2], "Shift-click T2 L while the 1–2 pair plays: added")
    precondition(toggleOctaMono(current: [0, 1, 16], single: nil, choice: octa[2]) == [0, 16], "Shift-click a selected channel turns only that one off")
    precondition(toggleOctaMono(current: [16], single: nil, choice: octa[25]).isEmpty, "Shift-click the last channel off: silence")
    precondition(toggleOctaMono(current: [16], single: nil, choice: octa[0]) == [0, 1, 16], "Shift-click a pair adds both of its channels")
    precondition(toggleOctaMono(current: [0, 1, 16], single: nil, choice: octa[0]) == [16], "Shift-click a lit pair removes both of its channels")
    precondition(octaClickToggling(octa[0], single: octa[0], channels: nil) == [], "second click on the only pair: silence, no replacement")
    precondition(octaClickToggling(octa[1], single: octa[1], channels: nil) == [], "second click on the only mono channel: silence")
    precondition(octaClickToggling(octa[2], single: octa[1], channels: nil) == nil, "click an unlit key: it becomes the selection")
    precondition(octaClickToggling(octa[0], single: octa[3], channels: nil) == nil, "T1 pair is not the T2 pair")
    precondition(octaClickToggling(octa[2], single: nil, channels: [0, 1, 16]) == [0, 16], "click one lit key of several: only it goes off")
    precondition(octaClickToggling(octa[0], single: nil, channels: [0, 1, 16]) == [16], "click a pair lit by both its channels: the whole pair goes off")
    precondition(octaClickToggling(octa[0], single: nil, channels: [0, 16]) == nil, "a half-selected pair is unlit: clicking selects it")
    precondition(octaClickToggling(octa[0], single: nil, channels: []) == nil, "from silence a click selects")
    let frames: [Float] = (0..<40).map { Float($0) }   // two frames × 20 channels
    let (dualL, dualR) = sumMonitorMix(frames, channels: 20, weights: octaMonoMix([0, 1]))
    let (pairL, pairR) = selectPair(frames, channels: 20, pair: 0)
    precondition(dualL == [1, 41] && dualR == dualL, "mono 1 + mono 2 = two centred signals in both speakers")
    precondition(pairL == [0, 20] && pairR == [1, 21] && (pairL != dualL || pairR != dualR), "the 1–2 pair keeps its own stereo routing")
    let (mainCueL, mainCueR) = sumMonitorMix(frames, channels: 20, weights: octaMonoMix([16, 19]))
    precondition(mainCueL == [35, 75] && mainCueR == mainCueL, "Main L + Cue R mix as independent mono channels")
    let gridWidth = OctaMetrics.width - 2 * OctaMetrics.margin, gridHeight = octaGridHeight(pairs: 10)
    let octaGrid = octaGridLayout(pairs: 10, width: gridWidth, height: gridHeight)
    precondition(octaGrid.keys.count == 30 && octaGrid.labels.count == 10 && octaGrid.modeKeys.count == 4, "one key per choice, one slot per pair, four mode keys")
    let gridBounds = NSRect(x: 0, y: 0, width: gridWidth, height: gridHeight)
    let placed = octaGrid.keys + octaGrid.labels + octaGrid.modeKeys
    precondition(placed.allSatisfy { gridBounds.contains($0) }, "everything fits the grid")
    for (a, first) in placed.enumerated() { for second in placed[(a + 1)...] { precondition(!first.intersects(second), "nothing overlaps") } }
    func keyX(_ pair: Int, _ offset: Int) -> CGFloat { octaGrid.keys[pair * 3 + offset].minX }
    precondition((0..<4).allSatisfy { octaGrid.labels[$0].minX == 0 && octaGrid.labels[$0 + 4].maxX == gridWidth }, "T1–T4 far left, T5–T8 far right")
    precondition((0..<4).allSatisfy { octaGrid.labels[$0].minY == octaGrid.labels[$0 + 4].minY && octaGrid.keys[$0 * 3].minY == octaGrid.keys[($0 + 4) * 3].minY },
                 "both halves share each row")
    precondition(octaGrid.labels[0].maxX < keyX(0, 0) && keyX(0, 0) < keyX(0, 1) && keyX(0, 1) < keyX(0, 2), "left: T | pair | L | R")
    precondition(keyX(4, 1) < keyX(4, 2) && keyX(4, 2) < keyX(4, 0) && octaGrid.keys[12].maxX < octaGrid.labels[4].minX, "right: L | R | pair | T")
    precondition(abs(keyX(0, 0) - (gridWidth - octaGrid.keys[12].maxX)) < 0.01 && abs(keyX(0, 2) - (gridWidth - octaGrid.keys[13].maxX)) < 0.01, "halves mirror exactly")
    precondition(octaGrid.keys[24].minY == octaGrid.keys[27].minY && octaGrid.keys[24].minY < octaGrid.keys[21].minY, "Main and Cue share the bottom row")
    precondition(keyX(9, 0) < keyX(9, 1) && keyX(9, 1) < keyX(9, 2) && octaGrid.labels[9].maxX <= keyX(9, 0) && keyX(9, 0) > gridWidth / 2, "right: CUE | 19–20 | 19 | 20")
    let centre = NSRect(x: OctaMetrics.sideWidth, y: octaGrid.divider.maxY, width: gridWidth - 2 * OctaMetrics.sideWidth, height: gridHeight - octaGrid.divider.maxY)
    precondition(centre.width > 100 && placed.allSatisfy { !$0.intersects(centre) }, "the centre above MAIN / CUE stays empty")
    let rytm = channelChoices(device: "rytm", count: 12, mono: false)
    precondition(rytm.count == 11 && rytm[0].name == "Main Out" && !rytm[0].mono)
    precondition(rytm[1].name == "BD" && rytm[1].index == 2 && rytm[1].mono)
    precondition(rytm[8].name == "CY/CB" && rytm[8].index == 9 && rytm[8].mono)
    precondition(rytm[9].index == 10 && rytm[10].index == 11)
    precondition(channelChoices(device: "rytm", count: 2, mono: false).count == 1)
    var incoming = TransportState()
    incoming.receive(0xFA, time: 1); precondition(incoming.playing == true && incoming.transportRevision == 1)
    for tick in 0...24 { incoming.receive(0xF8, time: 1 + Double(tick) / 48) }
    precondition(abs((incoming.bpm ?? 0) - 120) < 0.01 && incoming.transportRevision == 1)
    incoming.receive(0xFC, time: 2); precondition(incoming.playing == false)
    incoming.receive(0xFB, time: 3); precondition(incoming.playing == true)
    incoming.receive(0x90, time: 3); precondition(incoming.playing == true && incoming.transportRevision == 3)
    precondition(transportLights(playing: true) == (true, false) && transportLights(playing: false) == (false, true), "Play or Stop lit, never both")
    precondition(transportLights(playing: nil) == (false, false), "unknown transport: neither key lit")
    var shared = TransportState()
    shared.receive(0xFA, time: 4); shared.receive(0xFC, time: 5)
    precondition(transportLights(playing: shared.playing) == (false, true), "Stop after Play: Play goes dark")
    shared.receive(0xFB, time: 6)
    precondition(transportLights(playing: shared.playing) == (true, false), "Continue: Play lit, Stop dark")
    let packetMemory = UnsafeMutableRawPointer.allocate(byteCount: 2048, alignment: MemoryLayout<MIDIPacketList>.alignment)
    let list = packetMemory.bindMemory(to: MIDIPacketList.self, capacity: 1)
    var packet = MIDIPacketListInit(list)
    let sysex: [UInt8] = [0xF0] + Array(repeating: 0x01, count: 300) + [0xF7]
    sysex.withUnsafeBufferPointer { packet = MIDIPacketListAdd(list, 2048, packet, 0, $0.count, $0.baseAddress!) }
    let messages: [UInt8] = [0xFA, 0xFC, 0xFB]
    for byte in messages {
        var value = byte
        withUnsafePointer(to: &value) { packet = MIDIPacketListAdd(list, 2048, packet, 0, 1, $0) }
    }
    var decoded: [UInt8] = []
    consumeMIDIPackets(UnsafePointer(list)) { byte, _ in if [UInt8(0xFA), 0xFB, 0xFC].contains(byte) { decoded.append(byte) } }
    precondition(decoded == messages, "Variable-length MIDI packet decoding failed")
    packetMemory.deallocate()
    precondition(abs(clockTickNanos(bpm: 120) - 20_833_333.333) < 0.01, "24 PPQN interval at 120 BPM")
    let due = clockTicksDue(nextTick: 0, now: 0, horizon: 100_000_000, bpm: 120)
    precondition(due.ticks.count == 5 && due.ticks[1] == clockTickNanos(bpm: 120), "five ticks fit in a 100 ms lookahead at 120 BPM")
    precondition(abs(due.nextTick - 5 * clockTickNanos(bpm: 120)) < 0.01, "phase carries across batches")
    let carried = clockTicksDue(nextTick: due.nextTick, now: 100_000_000, horizon: 200_000_000, bpm: 120)
    precondition(carried.ticks.first == due.nextTick, "no tick is lost or doubled between batches")
    let faster = clockTicksDue(nextTick: due.nextTick, now: 100_000_000, horizon: 200_000_000, bpm: 240)
    precondition(faster.ticks.count == 10 && abs(faster.ticks[1] - faster.ticks[0] - clockTickNanos(bpm: 240)) < 0.01, "tempo change applies from the next batch")
    let resumed = clockTicksDue(nextTick: 0, now: 5_000_000_000, horizon: 5_100_000_000, bpm: 120)
    precondition(resumed.ticks.first == 5_000_000_000 && resumed.ticks.count == 5, "a stale phase resyncs instead of bursting missed ticks")
    precondition(clockTicksDue(nextTick: 50, now: 0, horizon: 40, bpm: 120).ticks.isEmpty, "nothing due before the horizon")
    let (mixL, mixR) = sumMonitorMix([1, 2, 3, 4, 5, 6], channels: 3, weights: [(0, 1, 0), (2, 0, 0.5)])
    precondition(mixL == [1,4] && mixR == [1.5,3], "Computer mixer coefficient routing failed")
    let (silent, _) = sumMonitorMix([1,2], channels: 2, weights: [])
    precondition(silent == [0], "Computer mixer mute failed")
    var parser = MIDIControlParser()
    let stream: [UInt8] = [0xF8, 0xB2, 94, 127, 0xF8, 94, 0, 0xF0, 1, 94, 0xF7, 94, 5, 0x90, 60, 100, 0xB0, 95, 10]
    var controls: [[UInt8]] = []
    for byte in stream { if let event = parser.receive(byte) { controls.append([event.channel, event.controller, event.value]) } }
    precondition(controls == [[2, 94, 127], [2, 94, 0], [0, 95, 10]], "CC parser: running status, clock and SysEx bytes")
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
    print("PASS: isolated Computer mix, stereo routing and mute")
    print("PASS: multi-packet MIDI transport after long SysEx; Play = Start only; no hardware messages sent")
    print("PASS: incoming MIDI Start/Continue/Stop, Play/Stop lit from one transport state, device-owned 120 BPM clock")
    print("PASS: continuous 24 PPQN clock scheduling: phase, tempo change, resync")
    print("PASS: Rytm hardware channel mapping, mono voices and stereo Main Mix")
    print("PASS: Track 8 Normal/Master and Cue Normal/Studio labels preserve routing")
    print("PASS: Octatrack ten pairs (T1–T8, Main, Cue), each stereo or L / R mono; pairs never cross")
    print("INFO: Octatrack panel font = \(panelFont(15).fontName)")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: false, playing: nil) == .play, "Space plays when state is unknown")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: false, playing: false) == .play)
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: false, playing: true) == .stop, "Space again stops")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: true, hovering: true, typing: false, playing: true) == .swallow, "held Space sends nothing more")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: false, typing: false, playing: true) == .pass, "pointer outside: Space is not ours")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: true, playing: false) == .pass, "typing in BPM keeps Space")
    precondition(octaSpaceAction(keyCode: 0, isRepeat: false, hovering: true, typing: false, playing: false) == .pass, "other keys pass")
    print("PASS: Octatrack Space = Play / Stop only while hovering, not typing, no repeats")
    let firstTap = tapTempo(taps: [], now: 10)
    precondition(firstTap.bpm == nil && firstTap.taps == [10], "one tap sets nothing")
    precondition(tapTempo(taps: [0, 0.5, 1.0], now: 1.5).bpm == 120, "taps every 0.5 s = 120 BPM")
    precondition(tapTempo(taps: [0], now: 3).bpm == nil, "a pause over 2 s starts again")
    precondition(tapTempo(taps: [0, 1, 2, 3, 4, 5], now: 6).taps.count == 5, "only the last five taps count")
    precondition(tapTempo(taps: [0], now: 0.05).bpm == MIDIClockGenerator.tempoRange.upperBound, "clamped to the clock range")
    print("PASS: Tap Tempo: averages the last taps, restarts after 2 s, clamped")
    print("PASS: Octatrack mirrored grid: T1–T4 left (T|pair|L|R), T5–T8 right (L|R|pair|T), MAIN/CUE row, empty centre, no overlaps")
    print("PASS: Octatrack Shift-click mono multi-selection: toggles, each channel centred, never the stereo pair; every key toggles, second click = off")
    precondition(OctaChannelLight.audioKey(selected: false, assigned: true) == .ready && OctaChannelLight.ready.capColor == octaReadyGreen, "audio ready = green")
    precondition(OctaChannelLight.audioKey(selected: true, assigned: true).capColor == octaAudioRed, "audio selected = red")
    precondition(OctaChannelLight.audioKey(selected: false, assigned: false).capColor == octaUnassignedGray, "audio unassigned = grey")
    precondition(OctaChannelLight.midiKey(selected: true, connected: true).capColor == octaMIDIYellow, "MIDI track selected = yellow")
    precondition(OctaChannelLight.midiKey(selected: false, connected: true) == .ready && OctaChannelLight.midiKey(selected: false, connected: false) == .unassigned, "MIDI idle = green, grey without port")
    precondition(!OctaChannelLight.ready.isSelected && !OctaChannelLight.unassigned.isSelected, "green and grey are idle")
    precondition(octaMIDIKeyFrames(width: 672).count == 8, "eight MIDI track keys")
    let labelChoices = channelChoices(device: "octa", count: 20, mono: false)
    func trackLight(_ pair: Int, _ monitored: Set<Int>, assigned: Bool = true, midi: Bool = false) -> OctaChannelLight {
        octaTrackLight(pair: pair, monitored: monitored, assigned: assigned, midiSelected: midi)
    }
    precondition(trackLight(0, [0]) == .audio && trackLight(0, [1]) == .audio, "T1 L or R = red")
    precondition(trackLight(0, octaMonitoredChannels(single: labelChoices[0], channels: nil)) == .audio, "T1 stereo = red")
    precondition(trackLight(1, [0, 1]) == .ready && trackLight(1, [], assigned: false) == .unassigned, "other tracks green / grey")
    precondition(trackLight(2, [], midi: true) == .midi && trackLight(2, [4], midi: true) == .audio, "MIDI yellow; audio red wins")
    precondition(trackLight(8, octaMonitoredChannels(single: labelChoices[24], channels: nil)) == .audio, "Main 17–18 = red")
    let trackSlots = octaGrid.labels[0..<8]
    precondition(trackSlots.allSatisfy { $0.size == trackSlots.first!.size && abs($0.width - $0.height) < 12 }, "eight identical, nearly square track keys")
    precondition(octaMonitoredChannels(single: labelChoices[24], channels: []).isEmpty, "last channel off = no red label")
    print("PASS: Octatrack lights: audio keys green / red / grey, separate MIDI track keys M1–M8 green / yellow / grey")
    print("PASS: Octatrack compact backlit track keys T1–T8: red audio > yellow MIDI > green / grey; Main / Cue audio only")
    print("PASS: Deluge mono 1–8 and stereo 1–2 / 3–4 / 5–6 / 7–8")
    print("PASS: octabam MAIN 17–18, stereo, mono, and invalid-pair handling")

    // Deluge song report: the reply layout is the firmware's (usb-song-report, docs/USB_AUDIO.md).
    let songJSON = "{\"^song\": {\"rev\": 77, \"name\": \"SONG012\", \"dir\": \"SONGS\", \"mainMix\": 1, \"count\": 3, \"offset\": 0, \"tracks\": [" +
        "{\"index\": 0, \"name\": \"KICKS\", \"type\": \"kit\", \"usb\": 1537}, {\"index\": 1, \"name\": \"\", \"type\": \"synth\", \"usb\": 1}, " +
        "{\"index\": 2, \"name\": \"VOX\", \"type\": \"audio\", \"usb\": 36}]}}"
    let songReply: [UInt8] = [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, 0x03] + Array(songJSON.utf8) + [0xF7]
    var songAssembler = SysExAssembler()
    var assembled: [[UInt8]] = []
    for byte in [0xF8] + songReply.prefix(20) + [0xF8] + songReply.dropFirst(20) {
        if let message = songAssembler.receive(byte) { assembled.append(message) }
    }
    precondition(assembled == [songReply], "real-time bytes inside a sysex are skipped, the message is whole")
    guard let song = parseDelugeSongReply(songReply) else { fatalError("song reply parses") }
    precondition(song.name == "SONG012" && song.rev == 77 && song.mainMix && song.count == 3 && song.tracks.count == 3)
    precondition(song.tracks[1].name.isEmpty && song.tracks[2].type == "audio", "an unnamed track stays unnamed")
    precondition(parseDelugeSongReply([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, 0x01] + Array("{\"^ping\": {}}".utf8) + [0xF7]) == nil)
    // 1537 = main + PAIR12 + PAIR34: with the main mix on 1–2 only 3–4 is heard.
    precondition(delugeRoutes(usb: 1537, mainMix: true) == [DelugeRoute(channel: 2, stereo: true)])
    precondition(delugeRoutes(usb: 1537, mainMix: false) == [DelugeRoute(channel: 0, stereo: true), DelugeRoute(channel: 2, stereo: true)])
    // 36 = CH2 + CH5 (mono); CH2 is hidden by the main mix.
    precondition(delugeRoutes(usb: 36, mainMix: true) == [DelugeRoute(channel: 4, stereo: false)])
    precondition(delugeRoutes(usb: 1, mainMix: false).isEmpty, "main outputs only = not on USB")
    let matrix = DelugeRoutingMatrix()
    matrix.tracks = song.tracks; matrix.mainMixOnUsb = true
    let cellCentre = { (row: Int, channel: Int) in
        NSPoint(x: DelugeMatrixMetrics.cellX(channel) + 10, y: DelugeMatrixMetrics.headerHeight + CGFloat(row) * DelugeMatrixMetrics.rowHeight + 10)
    }
    precondition(matrix.route(at: cellCentre(0, 3)) == DelugeRoute(channel: 2, stereo: true), "KICKS cell 4 = its 3–4 pair")
    precondition(matrix.route(at: cellCentre(0, 0)) == nil, "KICKS 1–2 is silenced by the main mix: nothing to monitor")
    precondition(matrix.route(at: cellCentre(2, 4)) == DelugeRoute(channel: 4, stereo: false), "VOX cell 5 = mono 5")
    precondition(matrix.route(at: cellCentre(1, 2)) == nil && matrix.route(at: cellCentre(3, 2)) == nil, "unrouted track, row past the end")
    precondition(DelugeMatrixMetrics.mixX + 20 <= 520, "matrix fits the 520 pt panel width")
    let request = delugeSongRequest(offset: 8, seq: 2)
    precondition(Array(request.prefix(7)) == [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x04, 0x02] && request.last == 0xF7)
    precondition(String(decoding: request.dropFirst(7).dropLast(), as: UTF8.self) == "{\"song\":{\"offset\":8,\"lines\":8}}")
    print("PASS: Deluge song report: sysex reassembly, track names as sent, routes per track, main mix hides 1–2")
    precondition(DelugeLogo.cells.count == 25 && DelugeLogo.rows.count == 10, "the firmware logo quantises to 25 squares on 11 × 10")
    precondition(DelugeLogo.cells.allSatisfy { $0.column >= 0 && $0.column < DelugeLogo.columns })
    precondition(DelugeLogo.svg().components(separatedBy: "<rect ").count - 1 == 25 && DelugeLogo.svg().contains("width=\"44\" height=\"40\""))
    precondition(Set(DelugeLogo.cells.map { "\($0.column),\($0.row)" }).count == 25, "no square drawn twice")
    precondition(delugeMainMixReadout(.unsupported).on == nil && delugeMainMixReadout(.disconnected).on == nil, "never claim a Main Mix state the Deluge did not report")
    precondition(delugeMainMixReadout(.ready(song)).on == true && delugeMainMixReadout(.ready(DelugeSong())).on == false)
    let quiet = [Float](repeating: 0, count: 8)
    var three = quiet; three[2] = 0.2
    let rme = (name: "UCX II", muted: false)
    let diagnose = { (cue: Bool, streaming: Bool, peaks: [Float], selected: [Int], volume: Double, output: (name: String, muted: Bool)?) in
        delugeDiagnosis(deviceFound: true, cueOpen: cue, streaming: streaming, peaks: peaks, selected: selected, volume: volume, output: output)
    }
    precondition(delugeDiagnosis(deviceFound: false, cueOpen: true, streaming: true, peaks: three, selected: [2], volume: 1, output: rme).text.hasPrefix("No Deluge USB"))
    precondition(diagnose(false, false, [], [0, 1], 0.5, rme).text.hasPrefix("CUE is off"), "case 3: CUE disabled")
    precondition(diagnose(true, false, [], [0, 1], 0.5, rme).text.contains("no audio buffers"))
    precondition(diagnose(true, true, quiet, [0, 1], 0.5, rme).text.contains("all USB channels silent"), "case 1: nothing arrives")
    precondition(diagnose(true, true, three, [0, 1], 0.5, rme).text == "Signal on USB 3, not on the selected 1, 2. Pick a pad with a green LED.", "case 2: other channel")
    precondition(diagnose(true, true, three, [2, 3], 0, rme).text.contains("Volume is at 0"), "case 4: volume")
    precondition(diagnose(true, true, three, [2], 0.5, (name: "UCX II", muted: true)).text.contains("UCX II is muted"), "case 4: muted output")
    let healthy = diagnose(true, true, three, [2, 3], 0.5, rme)
    precondition(healthy.text == "Signal on USB 3 → UCX II." && !healthy.problem)
    print(playbackMarkSelfTest())
    print(octaRemoteSelfTest())
    print(octaRemoteSyncSelfTest())
    print(octaCardSelfTest())
    print(octaCardShortcutSelfTest())
    print(octaCardKeysSelfTest())
    print(octaSamplerSelfTest())
    print(octaSliceEditSelfTest())
    print("PASS: Deluge panel: firmware pixel logo, Main Mix only as reported, track matrix hit-testing, signal diagnosis")
    print(delugeDeviceSelfTest())
    print(delugeFollowParamsSelfTest())
print(delugeCardFilesSelfTest())
print(delugeFollowSetupSelfTest())
print(delugePresetSelfTest())
print(delugePresetWindowSelfTest())
print(delugeCommandsSelfTest())
print(delugeParamsSelfTest())
    print(delugeInstrumentSelfTest())
    print(delugeScreenSelfTest())
    print(delugeFollowConfigSelfTest())
    print(delugeSynthPageSelfTest())
    print(hardwareKeySelfTest())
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
    print(rytmKeyboardSelfTest())
    print(rytmDriveSelfTest())
    print("PASS: Rytm recorder: Main + 8 voices + inputs channel map, REC_RYTM_NN takes never overwritten, 24-bit aligned stems read back")
} else {
    let app = NSApplication.shared
    let delegate = Monitor()
    app.delegate = delegate; app.setActivationPolicy(.accessory); app.run()
}
