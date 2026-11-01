import Foundation

// Analog Rytm MKII (OS 1.73) TRIG parameters for the SOUND › TRIG page. Manual OS 1.74: 11.7 TRIG MENU (page 1 and page 2
// EUCLIDEAN), 11.4 RETRIG MENU, 11.8 TRIGS SETUP, appendix C.1 / C.2 for CC / NRPN (MSB 3). These are not sound parameters:
// TRIG and EUCLID are stored with the pattern (pattern work buffer, SysEx 0x5A), RETRIG with the kit. Offsets from libanalogrytm
// `ar_pattern_track_t` / `ar_kit_t`, defaults and trig-flag bits from rytm-rs 0.1.3. Not yet measured on the hardware; every write
// is checked by read-back like the sound pages.

/// The pattern work buffer as decoded on OS 1.70+ (libanalogrytm AR_PATTERN_V5_SZ), and one track's block inside it.
enum RytmPatternLayout {
    static let size = 0x332D, tracksStart = 0x04, trackSize = 0x281
    static let plockStart = 0x2091, plockSize = 0x42, plockCount = 72
    static let globalQuantize = 0x3229
}

/// Note length codes 0–127 as the Rytm shows them, in steps (1 = 1/16): libanalogrytm's note_lengths table.
let rytmNoteLengths: [String] = {
    let groups: [(start: Double, step: Double, count: Int)] = [(0.125, 0.0625, 14), (1, 0.0625, 16), (2, 0.125, 16), (4, 0.25, 16),
                                                                (8, 0.5, 16), (16, 1, 16), (32, 2, 16), (64, 4, 16)]
    let named: [Double: String] = [1: "1/16", 2: "1/8", 4: "1/4", 8: "1/2", 16: "1/1", 32: "2/1", 64: "4/1", 128: "8/1"]
    var names = groups.flatMap { group in (0..<group.count).map { group.start + Double($0) * group.step } }
        .map { named[$0] ?? String(format: "%g", $0) }
    names += ["8/1", "INF"]
    return names
}()
let rytmRetrigRates = ["1/1", "1/2", "1/3", "1/4", "1/5", "1/6", "1/8", "1/10", "1/12", "1/16", "1/20", "1/24", "1/32", "1/40", "1/48", "1/64", "1/80"]
let rytmTrackSpeeds = ["2X", "3/2X", "1X", "3/4X", "1/2X", "1/4X", "1/8X"]
let rytmEuclidOperators = ["OR", "XOR", "AND", "SUB"]
private let onOff = ["OFF", "ON"]

private func listRange(_ format: RytmValueFormat, otherwise range: ClosedRange<Int>) -> ClosedRange<Int> {
    if case .list(let names) = format { return 0...(names.count - 1) }
    return range
}

/// A pattern-track parameter with a CC (appendix C.1 / C.2, NRPN MSB 3), offset relative to the track's pattern block.
private func trig(_ label: String, _ name: String, cc: UInt8, nrpn: UInt8, offset: Int, range: ClosedRange<Int> = 0...127,
                  _ format: RytmValueFormat = .plain, mask: Int? = nil, wordSize: Int = 1) -> RytmParam {
    var param = RytmParam(label, cc: cc, nrpn: nrpn, offset: offset, range: listRange(format, otherwise: range), format: format, name: name, nrpnMSB: 3)
    param.scope = .patternTrack; param.mask = mask; param.wordSize = wordSize
    return param
}
/// A value with no CC / NRPN in the manual: shown from the read-back, changed on the machine.
private func readOnly(_ label: String, _ name: String, scope: RytmParamScope, offset: Int, range: ClosedRange<Int> = 0...127,
                      _ format: RytmValueFormat = .plain, mask: Int? = nil, wordSize: Int = 1) -> RytmParam {
    var param = RytmParam(label, cc: 0, nrpn: 0, offset: offset, range: listRange(format, otherwise: range), format: format, verified: false, name: name)
    param.hasMIDI = false; param.scope = scope; param.mask = mask; param.wordSize = wordSize
    return param
}

/// The TRIG page's three blocks for one drum track (0–11): TRIG (menu page 1), EUCLID (page 2), RETRIG · SETUP.
func rytmTrigPages(track: Int) -> [RytmParamPage] {
    // Retrig is per track in the kit (4 bytes each from 0x9DF), ALWAYS ON one bit per track in the word at 0x9DD.
    let retrig = 0x9DF + 4 * track
    var euclidOperator = trig("OP", "Euclid Boolean Operator", cc: 88, nrpn: 10, offset: 0, .list(rytmEuclidOperators))
    euclidOperator.readable = false; euclidOperator.verified = false // libanalogrytm / rytm-rs have no field for it
    return [
        RytmParamPage(title: "TRIG", params: [
            trig("NOT", "Trig Note (60 = 0)", cc: 3, nrpn: 0, offset: 0x230, range: 36...84, .centered(60), mask: 0x7F),
            trig("VEL", "Trig Velocity", cc: 4, nrpn: 1, offset: 0x231, range: 1...127),
            trig("LEN", "Trig Length", cc: 5, nrpn: 2, offset: 0x232, .noteLength),
            readOnly("PRB", "Trig Probability", scope: .patternTrack, offset: 0x278, range: 0...100, .percent),
            trig("SYN", "Synth Trig", cc: 11, nrpn: 3, offset: 0x233, .list(onOff), mask: 0x0080, wordSize: 2),
            trig("SMP", "Sample Trig", cc: 12, nrpn: 4, offset: 0x233, .list(onOff), mask: 0x0100, wordSize: 2),
            trig("ENV", "Filter Envelope Trig", cc: 13, nrpn: 5, offset: 0x233, .list(onOff), mask: 0x0200, wordSize: 2),
            trig("LFO", "LFO Trig", cc: 14, nrpn: 6, offset: 0x233, .list(onOff), mask: 0x0400, wordSize: 2),
        ]),
        RytmParamPage(title: "EUCLID", params: [
            trig("PL1", "Pulse Generator 1", cc: 86, nrpn: 8, offset: 0x27A, range: 0...64),
            trig("PL2", "Pulse Generator 2", cc: 87, nrpn: 9, offset: 0x27B, range: 0...64),
            readOnly("LEN", "Track Length (ADVANCED scale)", scope: .patternTrack, offset: 0x235, range: 1...64),
            trig("EUC", "Euclidean Mode", cc: 117, nrpn: 14, offset: 0x279, .list(onOff), mask: 0x80),
            trig("RO1", "Rotation Generator 1", cc: 89, nrpn: 11, offset: 0x27C, range: 0...126, .centered(63)),
            trig("RO2", "Rotation Generator 2", cc: 90, nrpn: 12, offset: 0x27D, range: 0...126, .centered(63)),
            trig("TRO", "Track Rotation", cc: 91, nrpn: 13, offset: 0x27E, range: 0...126, .centered(63)),
            euclidOperator,
        ]),
        RytmParamPage(title: "RETRIG · SETUP", params: [
            readOnly("RTG", "Retrig Rate (kit)", scope: .kit, offset: retrig, .list(rytmRetrigRates)),
            readOnly("RLEN", "Retrig Length (kit)", scope: .kit, offset: retrig + 1, .noteLength),
            readOnly("RVEL", "Retrig Velocity Curve (kit)", scope: .kit, offset: retrig + 2, range: 0...255, .signed),
            readOnly("ALW", "Retrig Always On (kit)", scope: .kit, offset: 0x9DD, .list(onOff), mask: 1 << track, wordSize: 2),
            readOnly("SPD", "Track Speed (SCALE menu)", scope: .patternTrack, offset: 0x277, .list(rytmTrackSpeeds), mask: 0x07),
            readOnly("MIDI", "TRK SEND MIDI (TRIGS SETUP)", scope: .patternTrack, offset: 0x277, .list(onOff), mask: 0x80),
            readOnly("TQN", "Track Quantize (TRIGS SETUP)", scope: .patternTrack, offset: 0x236),
            readOnly("GQN", "Global Quantize (TRIGS SETUP, whole pattern)", scope: .pattern, offset: RytmPatternLayout.globalQuantize),
        ]),
    ]
}

/// One track's block of a decoded pattern, or nil when the pattern is not the OS 1.70+ layout.
func rytmPatternTrack(pattern: [UInt8], track: Int) -> [UInt8]? {
    guard pattern.count >= RytmPatternLayout.size, (0...12).contains(track) else { return nil }
    let start = RytmPatternLayout.tracksStart + track * RytmPatternLayout.trackSize
    return Array(pattern[start..<start + RytmPatternLayout.trackSize])
}

/// Per-step sequencer data of one track (p-lock lanes and the steps they lock), for the TRIG page's summary.
func rytmPatternLocks(pattern: [UInt8], track: Int) -> (lanes: Int, steps: Int) {
    guard pattern.count >= RytmPatternLayout.size else { return (0, 0) }
    var lanes = 0, steps = Set<Int>()
    for lane in 0..<RytmPatternLayout.plockCount {
        let start = RytmPatternLayout.plockStart + lane * RytmPatternLayout.plockSize
        guard pattern[start] != 0xFF, Int(pattern[start + 1]) == track else { continue }
        lanes += 1
        for step in 0..<64 where pattern[start + 2 + step] != 0xFF { steps.insert(step) }
    }
    return (lanes, steps.count)
}

/// SysEx request for the pattern work buffer (libanalogrytm `ar_pattern_request_x`: object type 2, number 128 + n).
func rytmPatternRequest() -> [UInt8] {
    var meta = ar_sysex_meta_t()
    meta.container_version.b.hi = 1; meta.container_version.b.lo = 1
    meta.obj_type = 2; meta.obj_nr = 128
    var bytes = [UInt8](repeating: 0, count: 15)
    _ = ar_sysex_request(&bytes, &meta)
    return bytes
}

/// Decodes a pattern dump (0x54 / 0x5A) to raw bytes, or nil when it is not a pattern.
func rytmDecodePattern(_ data: [UInt8]) -> [UInt8]? {
    var raw = [UInt8](repeating: 0, count: 32768), length = UInt32(0), meta = ar_sysex_meta_t()
    let ok = data.withUnsafeBufferPointer { buffer -> Bool in
        var source: UnsafePointer<UInt8>? = buffer.baseAddress, size = UInt32(buffer.count)
        return ar_sysex_to_raw(&raw, &source, &size, &length, &meta).rawValue == 0
    }
    guard ok, meta.obj_type == 2 else { return nil }
    return Array(raw.prefix(Int(length)))
}

/// Checks the TRIG tables against the manual and the pattern layout; prints one PASS line.
func rytmTrigSelfTest() -> String {
    precondition(rytmNoteLengths.count == 128 && rytmNoteLengths[14] == "1/16" && rytmNoteLengths[78] == "1/1" && rytmNoteLengths[126] == "8/1"
                 && rytmNoteLengths[127] == "INF" && rytmNoteLengths[0] == "0.125", "note length table")
    precondition(RytmPatternLayout.tracksStart + 13 * RytmPatternLayout.trackSize == RytmPatternLayout.plockStart
                 && RytmPatternLayout.plockStart + 72 * RytmPatternLayout.plockSize == 0x3321, "pattern V5 layout")
    let pages = rytmTrigPages(track: 3), trigPage = pages[0].params.compactMap { $0 }
    precondition(pages.map(\.title) == ["TRIG", "EUCLID", "RETRIG · SETUP"] && pages.allSatisfy { $0.params.count == 8 })
    let sendable = pages.flatMap(\.params).compactMap { $0 }.filter { $0.hasMIDI && $0.verified }
    precondition(Set(sendable.map(\.cc)) == [3, 4, 5, 11, 12, 13, 14, 86, 87, 89, 90, 91, 117] && sendable.allSatisfy { $0.nrpnMSB == 3 }, "appendix C.1/C.2 CCs")
    // rytm-rs defaults: note 60, velocity 100, flags 0x0380 (SYN SMP ENV on, LFO off), probability 100, rotations 63.
    var block = [UInt8](repeating: 0, count: RytmPatternLayout.trackSize)
    block[0x230] = 60 | 0x80; block[0x231] = 100; block[0x232] = 14; block[0x233] = 0x03; block[0x234] = 0x80; block[0x278] = 100
    block[0x277] = 0x82; block[0x279] = 128; block[0x27C] = 63
    let shown = trigPage.map { $0.display($0.value(in: block)) }
    precondition(shown == ["0", "100", "1/16", "100%", "ON", "ON", "ON", "OFF"], "TRIG defaults decode: \(shown)")
    let euclid = pages[1].params.compactMap { $0 }, setup = pages[2].params.compactMap { $0 }
    precondition(euclid[3].display(euclid[3].value(in: block)) == "ON" && euclid[4].display(euclid[4].value(in: block)) == "0" && euclid[7].value(in: block) == nil)
    precondition(setup[4].display(setup[4].value(in: block)) == "1X" && setup[5].display(setup[5].value(in: block)) == "ON")
    var kit = [UInt8](repeating: 0, count: 0xA10)
    kit[0x9DD] = 0; kit[0x9DE] = 0x08; kit[0x9DF + 12] = 9; kit[0x9DF + 14] = 0xC0
    precondition(setup[0].display(setup[0].value(in: kit)) == "1/16" && setup[2].display(setup[2].value(in: kit)) == "-64"
                 && setup[3].display(setup[3].value(in: kit)) == "ON" && rytmTrigPages(track: 2)[2].params[3]!.value(in: kit) == 0, "kit retrig, ALWAYS ON bit per track")
    precondition(trigPage[4].messages(value: 1, channel: 3) == [0xB3, 11, 1] && trigPage[0].messages(value: 99, channel: 0) == [0xB0, 3, 84], "CC encode, NOT clamps ±24")
    precondition(rytmPatternRequest() == [0xF0, 0x00, 0x20, 0x3C, 0x07, 0x00, 0x6A, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x05, 0xF7], "pattern work-buffer request (0x6A, like the kit's 0x68)")
    var pattern = [UInt8](repeating: 0xFF, count: RytmPatternLayout.size)
    pattern[0x2091] = 1; pattern[0x2092] = 3; pattern[0x2093 + 4] = 10; pattern[0x2093 + 12] = 20
    precondition(rytmPatternLocks(pattern: pattern, track: 3) == (1, 2) && rytmPatternLocks(pattern: pattern, track: 0) == (0, 0))
    return "PASS Rytm TRIG: \(pages.flatMap(\.params).count) trig parameters, \(sendable.count) sendable, pattern request + lock summary"
}
