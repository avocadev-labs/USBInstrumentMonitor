import Cocoa
import CoreMIDI

/// Registers the Deluge self-tests and command-line tools with the shared app.
final class DelugeMachineRegistration: MonitorMachineRegistration {
    override class var entry: MonitorMachineEntry {
        MonitorMachineEntry(order: 2, selfTest: delugeMachineSelfTest, commands: [
            MachineCommand(flag: "--render-deluge", argumentCount: 1) { delugeRenderInstrument(to: URL(fileURLWithPath: $0[0])) }
        ], machine: "deluge", makeLane: { DelugeLaneState(lane: $0) }, shortName: "DLG", title: "Deluge",
           liveHardware: "deluge", usbDevices: [USBDeviceID(vendor: 0x16d0, product: 0x0ce2)], logo: { delugeLogoImage() },
           styleFooterKeys: { keys in keys.forEach { applyDelugePad($0, fontSize: 12) } })
    }
}

/// Deluge self-tests that used to run inline in MonitorMain.swift.
private func delugeMachineSelfTest() {
    print("PASS: Deluge mono 1–8 and stereo 1–2 / 3–4 / 5–6 / 7–8")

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
}
