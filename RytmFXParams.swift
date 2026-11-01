import Foundation

// Analog Rytm MKII (OS 1.73) FX track for the SMPL › FX tab. The FX track belongs to the kit, not to a drum sound: CC / NRPN
// (MSB 2) go out on the global FX channel (manual appendix C.7), values are read from the kit dump at libanalogrytm `ar_kit_t`
// 0x7CA…0x813 (each value + one spare byte). Not yet measured on the hardware; every write is checked by kit read-back.

/// The link's index for the FX track; its MIDI channel is `RytmMixerLink.channels[12]` (global dump @0x18).
let rytmFXTrack = 12

/// One block of knobs: an FX page (DELAY, REVERB, DIST, COMP, LFO) or a TRIG page (TRIG, EUCLID, RETRIG).
struct RytmParamPage {
    let title: String
    let params: [RytmParam?]
}

private func fx(_ label: String, _ name: String, cc: UInt8, nrpn: UInt8, offset: Int, _ format: RytmValueFormat = .plain) -> RytmParam {
    var range = 0...127
    if case .list(let names) = format { range = 0...(names.count - 1) }
    return RytmParam(label, cc: cc, nrpn: nrpn, offset: offset, range: range, format: format, name: name, nrpnMSB: 2)
}

/// DOV and the DEL routing switch: CCs are documented, but libanalogrytm marks their dump bytes "?", so they stay locked
/// (no value shown, nothing sent) until one read-back on the Rytm confirms them.
private func unconfirmed(_ param: RytmParam) -> RytmParam {
    var param = param; param.readable = false; param.verified = false; return param
}

/// FX LFO: the manual lists no CC or NRPN for this page, so its values are shown from the kit dump only.
private func readOnly(_ label: String, _ name: String, offset: Int, _ format: RytmValueFormat = .plain, fine: Bool = false) -> RytmParam {
    var range = fine ? 0...16383 : 0...127
    if case .list(let names) = format { range = 0...(names.count - 1) }
    var param = RytmParam(label, cc: 0, nrpn: 0, offset: offset, range: range, fine: fine, format: format, verified: false, name: name)
    param.hasMIDI = false
    return param
}

/// FX LFO destination names by dump code (libanalogrytm `AR_FX_LFO_DEST_*`; codes 9, 17, 20, 29–36 are unused).
let rytmFXLFODestinations: [String] = {
    var names = Array(repeating: "--", count: 38)
    let known: [Int: String] = [0: "DLY TIM", 1: "DLY X", 2: "DLY WID", 3: "DLY FDB", 4: "DLY HPF", 5: "DLY LPF", 6: "DLY REV", 7: "DLY VOL",
                                8: "DLY DOV", 10: "REV PRE", 11: "REV DEC", 12: "REV FRQ", 13: "REV GAI", 14: "REV HPF", 15: "REV LPF",
                                16: "REV VOL", 18: "DIS AMT", 19: "DIS SYM", 21: "CMP THR", 22: "CMP ATK", 23: "CMP REL", 24: "CMP RAT",
                                25: "CMP SEQ", 26: "CMP MUP", 27: "CMP MIX", 28: "CMP VOL", 37: "NONE"]
    for (code, name) in known { names[code] = name }
    return names
}()

let rytmFXPages = [
    RytmParamPage(title: "DELAY", params: [
        fx("TIM", "Delay Time (128th notes, 32 = 1 beat)", cc: 16, nrpn: 0, offset: 0x7CA),
        fx("X", "Ping-pong", cc: 17, nrpn: 1, offset: 0x7CC, .list(["OFF", "ON"])),
        fx("WID", "Stereo Width", cc: 18, nrpn: 2, offset: 0x7CE, .bipolar),
        fx("FDB", "Feedback", cc: 19, nrpn: 3, offset: 0x7D0),
        fx("HPF", "Delay HP Filter", cc: 20, nrpn: 4, offset: 0x7D2),
        fx("LPF", "Delay LP Filter", cc: 21, nrpn: 5, offset: 0x7D4),
        fx("REV", "Delay → Reverb Send", cc: 22, nrpn: 6, offset: 0x7D6),
        fx("VOL", "Delay Mix Volume", cc: 23, nrpn: 7, offset: 0x7D8),
    ]),
    RytmParamPage(title: "REVERB", params: [
        fx("PRE", "Reverb Pre-delay", cc: 24, nrpn: 8, offset: 0x7DE),
        fx("DEC", "Reverb Decay", cc: 25, nrpn: 9, offset: 0x7E0),
        fx("FRQ", "Shelving Frequency", cc: 26, nrpn: 10, offset: 0x7E2),
        fx("GAI", "Shelving Gain", cc: 27, nrpn: 11, offset: 0x7E4),
        fx("HPF", "Reverb HP Filter", cc: 28, nrpn: 12, offset: 0x7E6),
        fx("LPF", "Reverb LP Filter", cc: 29, nrpn: 13, offset: 0x7E8),
        fx("VOL", "Reverb Mix Volume", cc: 31, nrpn: 15, offset: 0x7EA),
        nil,
    ]),
    RytmParamPage(title: "DIST", params: [
        fx("AMT", "Distortion Amount", cc: 70, nrpn: 16, offset: 0x7EE),
        fx("SYM", "Distortion Symmetry", cc: 71, nrpn: 17, offset: 0x7F0, .bipolar),
        unconfirmed(fx("DOV", "Delay Overdrive", cc: 72, nrpn: 18, offset: 0x7DA)),
        unconfirmed(fx("DEL", "Delay before / after Dist + Comp", cc: 76, nrpn: 22, offset: 0x7DC, .list(["PRE", "POST"]))),
        fx("REV", "Reverb before / after Dist + Comp", cc: 77, nrpn: 23, offset: 0x7EC, .list(["PRE", "POST"])),
        nil, nil, nil,
    ]),
    RytmParamPage(title: "COMP", params: [
        fx("THR", "Compressor Threshold", cc: 78, nrpn: 24, offset: 0x7F4),
        fx("ATK", "Attack (ms)", cc: 79, nrpn: 25, offset: 0x7F6, .list(["0.03", "0.1", "0.3", "1", "3", "10", "30"])),
        fx("REL", "Release (s)", cc: 80, nrpn: 26, offset: 0x7F8, .list(["0.1", "0.2", "0.4", "0.6", "1", "2", "A1", "A2"])),
        fx("MUP", "Makeup Gain", cc: 81, nrpn: 27, offset: 0x7FE),
        fx("RAT", "Ratio", cc: 82, nrpn: 28, offset: 0x7FA, .list(["1:2", "1:4", "1:8", "MAX"])),
        fx("SEQ", "Sidechain EQ", cc: 83, nrpn: 29, offset: 0x7FC, .list(["OFF", "LPF", "HPF", "HIT"])),
        fx("MIX", "Dry / Wet Mix", cc: 84, nrpn: 30, offset: 0x800),
        fx("VOL", "Compressor Output Volume", cc: 85, nrpn: 31, offset: 0x802),
    ]),
    RytmParamPage(title: "LFO", params: [
        readOnly("SPD", "FX LFO Speed", offset: 0x804, .bipolar),
        readOnly("MUL", "FX LFO Multiplier", offset: 0x806, .list(rytmLFOMultipliers)),
        readOnly("FAD", "FX LFO Fade In / Out", offset: 0x808, .bipolar),
        readOnly("DST", "FX LFO Destination", offset: 0x80A, .list(rytmFXLFODestinations)),
        readOnly("WAV", "FX LFO Waveform", offset: 0x80C, .list(rytmLFOWaves)),
        readOnly("SPH", "FX LFO Start Phase", offset: 0x80E),
        readOnly("MOD", "FX LFO Trig Mode", offset: 0x810, .list(rytmLFOModes)),
        readOnly("DEP", "FX LFO Depth", offset: 0x812, .depth, fine: true),
    ]),
]

/// Every FX track parameter, for read-back settling and incoming CC / NRPN.
let rytmFXParams = rytmFXPages.flatMap(\.params).compactMap { $0 }

let rytmFXNote = "FX = the kit's FX track (one per kit, not per drum track). DELAY / REVERB / DIST / COMP: CC + NRPN 2:n on the FX channel " +
    "(manual C.7), values read back from the kit dump; not yet measured on this Rytm, so watch the dot (red = the Rytm kept its value). " +
    "DOV and DEL routing stay locked until their dump bytes are confirmed. FX LFO has no CC / NRPN: read only, edit it on the machine."

/// LIBRARY footnote: what lives where, and what the Mac cannot reach.
let rytmLibraryNote = "PROJECT: 127 sample slots (64 MB). SOUND POOL (128 per project) and +DRIVE SOUNDS (4096) are loaded on the machine only; " +
    "recordings land in +Drive /recorded, Transfer / C6 uploads in /incoming. Assign = SMP on the selected track (CC 27)."

/// Checks the FX table against the manual's numbering and the kit layout; prints one PASS line.
func rytmFXSelfTest() -> String {
    let params = rytmFXPages.flatMap(\.params).compactMap { $0 }
    let sendable = params.filter { $0.hasMIDI && $0.verified }
    precondition(Set(sendable.map(\.cc)).count == sendable.count && sendable.allSatisfy { $0.nrpnMSB == 2 }, "one CC per FX parameter, NRPN MSB 2")
    precondition(params.allSatisfy { (0x7CA...0x813).contains($0.offset) && ($0.offset - 0x7CA) % 2 == 0 }, "FX bytes inside ar_kit_t 0x7CA…0x813")
    precondition(Set(params.map(\.offset)).count == params.count, "one dump byte per FX parameter")
    var kit = [UInt8](repeating: 0, count: 0x814)
    kit[0x7CE] = 64; kit[0x7FA] = 3; kit[0x80A] = 37; kit[0x7DA] = 99
    let page = { (title: String) in rytmFXPages.first { $0.title == title }!.params.compactMap { $0 } }
    precondition(page("DELAY")[2].display(page("DELAY")[2].value(in: kit)) == "0" && page("COMP")[4].display(3) == "MAX")
    precondition(page("LFO")[3].display(page("LFO")[3].value(in: kit)) == "NONE" && !page("LFO").contains { $0.hasMIDI })
    precondition(page("DIST")[2].value(in: kit) == nil, "unconfirmed DOV shows no value")
    precondition(page("REVERB")[6].messages(value: 100, channel: 12) == [0xBC, 31, 100], "reverb VOL = CC 31 (CC 30 unused)")
    return "PASS Rytm FX: \(params.count) FX track parameters, \(sendable.count) sendable"
}
