import Foundation

// Analog Rytm MKII (OS 1.73) sound parameters for the SAMPLER view: CC / NRPN numbers from the manual's appendix C,
// sound-dump offsets from libanalogrytm `ar_sound_t`, both checked against the connected Rytm on 2026-10-31
// (CC → kit work-buffer read-back on every track that has a MIDI channel). See RYTM_SAMPLER.md.

/// Byte offsets inside one 162-byte sound of the kit dump (kit raw offset 0x2E + 162 × track).
enum RytmSoundOffset {
    static let kitTracks = 0x2E, soundSize = 162
    static let synth = 0x1C, machine = 0x7C
    /// 16-byte identity of the loaded sample (the settings slot table holds the same 16 bytes per slot).
    static let sampleIdentity = 0x7E
}

/// How a parameter's value reads on the Rytm's screen.
enum RytmValueFormat: Equatable {
    case plain
    /// 64 = 0 (TUN, FIN, ENV, PAN, SPD, FAD).
    case bipolar
    case list([String])
    /// SMP: 0 = OFF, then the slot number.
    case slot
    /// STA / END: 0–120 with 1/128 steps (value = whole × 128 + fraction).
    case position
    /// LFO DEP: 14-bit, 8192 = 0, shown as −128.00 … +127.98.
    case depth
    /// AMP DEC: 127 = INF.
    case decay
    /// Two-byte value shown with two decimals; `fineBipolar` has 64.00 = 0 (fine TUN / DET of the newer machines).
    case fine, fineBipolar
    /// LFO DEST: the value is the CC 105 index (`rytmLFODestinations`), not the dump code.
    case lfoDestination
    /// Shown relative to a centre value (TRIG NOT: 60 = 0, EUCLID RO1/RO2/TRO: 63 = 0).
    case centered(Int)
    /// TRIG LEN / RETRIG LEN: index into `rytmNoteLengths` (0.125 … 128 steps, INF).
    case noteLength
    /// Two's-complement byte, −128…+127 (RETRIG VEL CURVE).
    case signed
    case percent
}

/// Which read-back holds a parameter.
enum RytmParamScope: Equatable {
    /// The track's 162-byte sound in the kit work buffer (or the whole kit for the FX track).
    case sound
    /// The whole kit work buffer (per-track kit settings such as RETRIG).
    case kit
    /// The track's 641-byte block of the pattern work buffer (TRIG defaults, EUCLID, track setup).
    case patternTrack
    /// The whole pattern work buffer.
    case pattern
}

/// One editable sound parameter.
struct RytmParam: Equatable {
    /// Screen label, e.g. "TUN".
    let label: String
    let cc: UInt8
    /// NRPN LSB index.
    let nrpn: UInt8
    /// NRPN MSB: 1 for every track sound parameter, other values for the FX track (manual appendix C).
    var nrpnMSB: UInt8 = 1
    /// Offset of the value byte inside the sound.
    let offset: Int
    let range: ClosedRange<Int>
    /// Two-byte parameter: value = MSB × 128 + LSB, sent as NRPN with data LSB (the dump stores LSB × 2).
    let fine: Bool
    let format: RytmValueFormat
    /// false = the CC order of this slot is not confirmed (manual table missing or wrong); the knob stays disabled.
    var verified = true
    /// Full name as in the manual (tooltips); the screen label when no longer name is known.
    let name: String
    /// false = no CC / NRPN exists for it (FX LFO): shown from the dump, never sent.
    var hasMIDI = true
    /// false = its dump offset is not confirmed: no value is shown and nothing is sent.
    var readable = true
    var scope = RytmParamScope.sound
    /// Bits of a packed byte or big-endian word (`wordSize` 2) that hold the value, shifted down; nil = the whole byte.
    var mask: Int?
    var wordSize = 1
    init(_ label: String, cc: UInt8, nrpn: UInt8, offset: Int, range: ClosedRange<Int> = 0...127, fine: Bool = false, format: RytmValueFormat = .plain,
         verified: Bool = true, name: String? = nil, nrpnMSB: UInt8 = 1) {
        self.label = label; self.name = name ?? label; self.nrpnMSB = nrpnMSB; self.cc = cc; self.nrpn = nrpn; self.offset = offset; self.range = range
        self.fine = fine; self.format = format; self.verified = verified
    }

    /// The value as the Rytm stores it in a dump.
    /// - Parameter sound: the 162 bytes of one track's sound, or the whole kit for FX track parameters.
    /// - Returns: the knob value, or nil when the dump is too short or holds a code this table does not know.
    func value(in sound: [UInt8]) -> Int? {
        guard readable, sound.count > offset + max(fine ? 1 : 0, wordSize - 1) else { return nil }
        if format == .lfoDestination { return rytmLFODestinationCodes.firstIndex(of: Int(sound[offset])) }
        if let mask {
            let word = sound[offset..<offset + wordSize].reduce(0) { $0 << 8 | Int($1) }
            return (word & mask) >> mask.trailingZeroBitCount
        }
        let msb = Int(sound[offset])
        return fine ? msb * 128 + Int(sound[offset + 1]) >> 1 : msb
    }
    /// MIDI bytes that set `value` on a track's channel: CC for 7-bit values, NRPN with data LSB for two-byte ones.
    func messages(value: Int, channel: UInt8) -> [UInt8] {
        let status = 0xB0 | (channel & 0x0F), clamped = min(max(value, range.lowerBound), range.upperBound)
        guard fine else { return [status, cc, UInt8(clamped)] }
        return [status, 99, nrpnMSB, status, 98, nrpn, status, 6, UInt8(clamped >> 7), status, 38, UInt8(clamped & 0x7F)]
    }
    /// Value text as on the machine's screen.
    func display(_ value: Int?) -> String {
        guard let value else { return "--" }
        switch format {
        case .plain: return "\(value)"
        case .bipolar: return value == 64 ? "0" : String(format: "%+d", value - 64)
        case .list(let names): return names.indices.contains(value) ? names[value] : "\(value)"
        case .slot: return value == 0 ? "OFF" : "\(value)"
        case .position: return String(format: "%.2f", Double(value) / 128)
        case .depth: return String(format: "%+.2f", Double(value - 8192) / 64)
        case .decay: return value == 127 ? "INF" : "\(value)"
        case .fine: return String(format: "%.2f", Double(value) / 128)
        case .fineBipolar: return String(format: "%+.2f", Double(value - 8192) / 128)
        case .lfoDestination: return rytmLFODestinationNames.indices.contains(value) ? rytmLFODestinationNames[value] : "\(value)"
        case .centered(let centre): return value == centre ? "0" : String(format: "%+d", value - centre)
        case .noteLength: return rytmNoteLengths.indices.contains(value) ? rytmNoteLengths[value] : "\(value)"
        case .signed: return String(format: "%+d", Int(Int8(truncatingIfNeeded: value)))
        case .percent: return "\(value)%"
        }
    }
    /// Value for ⌥-click (centre for bipolar controls, the range start otherwise).
    var resetValue: Int {
        switch format {
        case .bipolar: return 64
        case .centered(let centre): return centre
        case .depth, .fineBipolar: return 8192
        default: return range.lowerBound
        }
    }
}

/// The parameter's MIDI address as shown under its knob: CC first, NRPN second; two-byte values go out as NRPN only.
func rytmMIDIAddress(_ param: RytmParam) -> String {
    guard param.hasMIDI else { return "NO MIDI\nREAD ONLY" }
    let nrpn = "NRPN \(param.nrpnMSB):\(param.nrpn)"
    if param.fine { return "\(nrpn)\n14-BIT" }
    if param.format == .lfoDestination { return "CC \(param.cc) INDEX\n\(nrpn)" }
    return "CC \(param.cc)\n\(nrpn)"
}

let rytmFilterTypes = ["LP2", "LP1", "BP", "HP1", "HP2", "BS", "PK"]
let rytmLFOWaves = ["TRI", "SIN", "SQR", "SAW", "EXP", "RMP", "RND"]
let rytmLFOModes = ["FRE", "TRG", "HLD", "ONE", "HLF"]
let rytmLFOMultipliers = ["×1", "×2", "×4", "×8", "×16", "×32", "×64", "×128", "×256", "×512", "×1K", "×2K",
                          ".1", ".2", ".4", ".8", ".16", ".32", ".64", ".128", ".256", ".512", ".1K", ".2K"]
/// Dump code for each CC 105 value 0–41 (measured twice on the Rytm, both directions).
let rytmLFODestinationCodes = [41, 34, 37, 39, 36, 33, 35, 38, 40, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
                               23, 16, 18, 17, 19, 20, 21, 22, 24, 25, 26, 27, 31, 30, 32, 28, 29]
/// Names of the CC 105 values in the same order (dump codes named after the NRPN table / libanalogrytm).
let rytmLFODestinationNames = ["NONE", "LFO MUL", "LFO WAV", "LFO TRG", "LFO DST", "LFO SPD", "LFO FAD", "LFO SPH", "LFO DEP",
                               "SYN 1", "SYN 2", "SYN 3", "SYN 4", "SYN 5", "SYN 6", "SYN 7", "SYN 8",
                               "SMP TUN", "SMP FIN", "SMP BR", "SMP SMP", "SMP STA", "SMP END", "SMP LOP", "SMP LEV",
                               "FLT ENV", "FLT ATK", "FLT SUS", "FLT DEC", "FLT REL", "FLT FRQ", "FLT RES", "FLT TYP",
                               "AMP ATK", "AMP HLD", "AMP DEC", "AMP OVR", "AMP VOL", "AMP PAN", "AMP ACC", "AMP DEL", "AMP REV"]

/// SMPL page 1, in screen order.
let rytmSampleParams = [
    RytmParam("TUN", cc: 24, nrpn: 8, offset: 0x2C, range: 40...88, format: .bipolar, name: "Tune"),
    RytmParam("FIN", cc: 25, nrpn: 9, offset: 0x2E, format: .bipolar, name: "Fine Tune"),
    RytmParam("BR", cc: 26, nrpn: 10, offset: 0x32, name: "Bit Reduction"),
    RytmParam("SMP", cc: 27, nrpn: 11, offset: 0x30, format: .slot, name: "Sample Slot"),
    RytmParam("STA", cc: 28, nrpn: 12, offset: 0x34, range: 0...(120 * 128), fine: true, format: .position, name: "Start"),
    RytmParam("END", cc: 29, nrpn: 13, offset: 0x36, range: 0...(120 * 128), fine: true, format: .position, name: "End"),
    RytmParam("LOP", cc: 30, nrpn: 14, offset: 0x38, range: 0...1, format: .list(["OFF", "ON"]), name: "Loop"),
    RytmParam("LEV", cc: 31, nrpn: 15, offset: 0x3A, name: "Level"),
]
let rytmFilterParams = [
    RytmParam("ATK", cc: 70, nrpn: 16, offset: 0x3C, name: "Filter Attack"),
    RytmParam("DEC", cc: 71, nrpn: 17, offset: 0x40, name: "Filter Decay"),
    RytmParam("SUS", cc: 72, nrpn: 18, offset: 0x3E, name: "Filter Sustain"),
    RytmParam("REL", cc: 73, nrpn: 19, offset: 0x42, name: "Filter Release"),
    RytmParam("FRQ", cc: 74, nrpn: 20, offset: 0x44, name: "Filter Frequency"),
    RytmParam("RES", cc: 75, nrpn: 21, offset: 0x46, name: "Filter Resonance"),
    RytmParam("TYP", cc: 76, nrpn: 22, offset: 0x48, range: 0...6, format: .list(rytmFilterTypes), name: "Filter Type"),
    RytmParam("ENV", cc: 77, nrpn: 23, offset: 0x4A, format: .bipolar, name: "Filter Envelope Depth"),
]
let rytmAmpParams = [
    RytmParam("ATK", cc: 78, nrpn: 24, offset: 0x4C, name: "Amp Attack"),
    RytmParam("HLD", cc: 79, nrpn: 25, offset: 0x4E, name: "Amp Hold"),
    RytmParam("DEC", cc: 80, nrpn: 26, offset: 0x50, format: .decay, name: "Amp Decay"),
    RytmParam("OVR", cc: 81, nrpn: 27, offset: 0x52, name: "Overdrive"),
    RytmParam("DEL", cc: 82, nrpn: 28, offset: 0x54, name: "Delay Send"),
    RytmParam("REV", cc: 83, nrpn: 29, offset: 0x56, name: "Reverb Send"),
    RytmParam("PAN", cc: 10, nrpn: 30, offset: 0x58, format: .bipolar, name: "Pan"),
    RytmParam("VOL", cc: 7, nrpn: 31, offset: 0x5A, name: "Volume"),
]
let rytmLFOParams = [
    RytmParam("SPD", cc: 102, nrpn: 32, offset: 0x5E, format: .bipolar, name: "LFO Speed"),
    RytmParam("MUL", cc: 103, nrpn: 33, offset: 0x60, range: 0...23, format: .list(rytmLFOMultipliers), name: "LFO Multiplier"),
    RytmParam("FAD", cc: 104, nrpn: 34, offset: 0x62, format: .bipolar, name: "LFO Fade"),
    RytmParam("DST", cc: 105, nrpn: 35, offset: 0x64, range: 0...41, format: .lfoDestination, name: "LFO Destination"),
    RytmParam("WAV", cc: 106, nrpn: 36, offset: 0x66, range: 0...6, format: .list(rytmLFOWaves), name: "LFO Waveform"),
    RytmParam("SPH", cc: 107, nrpn: 37, offset: 0x68, name: "LFO Start Phase"),
    RytmParam("MOD", cc: 108, nrpn: 38, offset: 0x6A, range: 0...4, format: .list(rytmLFOModes), name: "LFO Trig Mode"),
    RytmParam("DEP", cc: 109, nrpn: 39, offset: 0x6C, range: 0...16383, fine: true, format: .depth, name: "LFO Depth"),
]

/// A drum machine and its SRC page.
struct RytmMachine {
    let id: Int
    let name: String
    /// Dump slots 1–8 in screen order; nil = unused slot.
    let slots: [RytmParam?]
}

/// One SRC-page slot: label, position in the machine's CC 16–23 order (manual C.8), value format.
private struct SynthSlot {
    let label: String, order: Int, format: RytmValueFormat, fine: Bool, verified: Bool
    init(_ label: String, _ order: Int, _ format: RytmValueFormat = .plain, fine: Bool = false, verified: Bool = true) {
        self.label = label; self.order = order; self.format = format; self.fine = fine; self.verified = verified
    }
}

private func machine(_ id: Int, _ name: String, _ slots: [SynthSlot?]) -> RytmMachine {
    let params = slots.enumerated().map { slot, entry -> RytmParam? in
        guard let entry else { return nil }
        let range: ClosedRange<Int>
        if case .list(let names) = entry.format { range = 0...(names.count - 1) } else { range = entry.fine ? 0...16383 : 0...127 }
        return RytmParam(entry.label, cc: UInt8(16 + entry.order), nrpn: UInt8(entry.order), offset: RytmSoundOffset.synth + 2 * slot,
                         range: range, fine: entry.fine, format: entry.format, verified: entry.verified)
    }
    return RytmMachine(id: id, name: name, slots: params + Array(repeating: nil, count: 8 - params.count))
}

private let bdWaves = ["SINA", "SINB", "ASINA", "ASINB", "TRIA", "TRIB", "SSAWA", "SSAWB", "SAWA", "SAWB", "SQRA", "SQRB"]
private let lev = SynthSlot("LEV", 0), tun = SynthSlot("TUN", 1, .bipolar), dec = SynthSlot("DEC", 2)
/// Fine (two-byte) tune, used by the newer machines since FW 1.70.
private let tunFine = SynthSlot("TUN", 1, .fineBipolar, fine: true)

/// Every machine of OS 1.73, keyed by its dump id (= the CC 15 value). Slot → CC order joined by parameter name from the
/// SDK slot list and the manual's C.8 tables; SY DUAL VCO, UT NOISE, RS HARD, CP, XT, CH, CY and CB were measured.
let rytmMachines: [Int: RytmMachine] = Dictionary(uniqueKeysWithValues: [
    machine(0, "BD HARD", [lev, tun, dec, SynthSlot("HLD", 3), SynthSlot("SWT", 4), SynthSlot("SNP", 5), SynthSlot("WAV", 6), SynthSlot("TIC", 7)]),
    machine(1, "BD CLASSIC", [lev, tun, dec, SynthSlot("HLD", 3), SynthSlot("SWT", 4), SynthSlot("SWD", 5), SynthSlot("WAV", 6), SynthSlot("TRA", 7)]),
    machine(2, "SD HARD", [lev, tun, dec, SynthSlot("SWD", 3), SynthSlot("TIC", 4), SynthSlot("NOD", 5), SynthSlot("NOL", 6), SynthSlot("SWT", 7)]),
    machine(3, "SD CLASSIC", [lev, tun, dec, SynthSlot("DET", 3), SynthSlot("SNP", 4), SynthSlot("NOD", 5), SynthSlot("NOL", 6), SynthSlot("BAL", 7, .bipolar)]),
    machine(4, "RS HARD", [lev, tun, dec, SynthSlot("SWD", 3), SynthSlot("TIC", 4), SynthSlot("NOL", 5), SynthSlot("SYN", 6), SynthSlot("SWT", 7)]),
    machine(5, "RS CLASSIC", [lev, SynthSlot("T1", 1, .bipolar), dec, SynthSlot("BAL", 3, .bipolar), SynthSlot("T2", 4, .bipolar), SynthSlot("SYM", 5, .bipolar), SynthSlot("NOL", 6), SynthSlot("TIC", 7)]),
    machine(6, "CP CLASSIC", [lev, SynthSlot("TON", 1), SynthSlot("NOD", 2), SynthSlot("NUM", 3), SynthSlot("RAT", 4), SynthSlot("NOL", 5), SynthSlot("RND", 6), SynthSlot("CPD", 7)]),
    machine(7, "BT CLASSIC", [lev, tun, dec, nil, SynthSlot("NOL", 4), SynthSlot("SNP", 5, .list(["0", "1", "2", "3"])), SynthSlot("SWD", 3)]),
    machine(8, "XT CLASSIC", [lev, tun, dec, SynthSlot("SWD", 3), SynthSlot("SWT", 4), SynthSlot("NOD", 5), SynthSlot("NOL", 6), SynthSlot("TON", 7, .bipolar)]),
    machine(9, "CH CLASSIC", [lev, tun, dec, SynthSlot("COL", 3, .bipolar)]),
    machine(10, "OH CLASSIC", [lev, tun, dec, SynthSlot("COL", 3, .bipolar)]),
    machine(11, "CY CLASSIC", [lev, tun, dec, SynthSlot("COL", 3, .bipolar), SynthSlot("TON", 4, .bipolar)]),
    machine(12, "CB CLASSIC", [lev, tun, dec, SynthSlot("DET", 3), SynthSlot("PW1", 4, .bipolar), SynthSlot("PW2", 5, .bipolar)]),
    machine(13, "BD FM", [lev, tun, dec, SynthSlot("FMA", 3), SynthSlot("SWT", 4), SynthSlot("FMS", 5), SynthSlot("FMD", 6), SynthSlot("FMT", 7, .bipolar)]),
    machine(14, "SD FM", [lev, tun, dec, SynthSlot("FMT", 3, .bipolar), SynthSlot("FMD", 4), SynthSlot("NOD", 5), SynthSlot("NOL", 6), SynthSlot("FMA", 7)]),
    machine(15, "UT NOISE", [lev, SynthSlot("LPF", 1), dec, SynthSlot("HPF", 6), SynthSlot("LPQ", 5), SynthSlot("ATK", 7), SynthSlot("SWT", 4), SynthSlot("SWD", 3, .bipolar)]),
    machine(16, "UT IMPULSE", [lev, SynthSlot("ATK", 1), dec, nil, nil, nil, nil, SynthSlot("POL", 3, .list(["POS", "NEG"]))]),
    machine(17, "CH METALLIC", [lev, tun, dec]),
    machine(18, "OH METALLIC", [lev, tun, dec]),
    machine(19, "CY METALLIC", [lev, tun, dec, SynthSlot("TON", 3, .bipolar), SynthSlot("TRD", 4)]),
    machine(20, "CB METALLIC", [lev, tun, dec, SynthSlot("DET", 3), SynthSlot("PW1", 4, .bipolar), SynthSlot("PW2", 5, .bipolar)]),
    // The manual's BD PLASTIC CC table repeats BD SILKY's names, so slots 4–8 stay disabled until measured.
    machine(21, "BD PLASTIC", [lev, tun, dec, SynthSlot("TYP", 3, verified: false), SynthSlot("MOD", 4, verified: false), SynthSlot("SWT", 5, verified: false), SynthSlot("SWD", 6, verified: false), SynthSlot("TIC", 7, verified: false)]),
    machine(22, "BD SILKY", [lev, tun, dec, SynthSlot("HLD", 5), SynthSlot("SWT", 4), SynthSlot("SWD", 3), SynthSlot("DUS", 7), SynthSlot("CLK", 6)]),
    machine(23, "SD NATURAL", [lev, tun, SynthSlot("BDY", 2), SynthSlot("DEC", 3), SynthSlot("BAL", 5), SynthSlot("LPF", 4), SynthSlot("HPF", 7), SynthSlot("RES", 6)]),
    machine(24, "HH BASIC", [lev, tun, dec, SynthSlot("TON", 3, .bipolar), SynthSlot("TRD", 4), SynthSlot("RST", 5, .list(["OFF", "ON"]))]),
    machine(25, "CY RIDE", [lev, tun, dec, SynthSlot("TYP", 4, .list(["A", "B", "C", "D"])), SynthSlot("HIT", 3), SynthSlot("C1", 5), SynthSlot("C2", 6), SynthSlot("C3", 7)]),
    machine(26, "BD SHARP", [lev, tun, dec, SynthSlot("HLD", 5), SynthSlot("SWT", 4), SynthSlot("SWD", 3), SynthSlot("WAV", 7, .list(bdWaves)), SynthSlot("TIC", 6)]),
    machine(27, "DISABLE", []),
    machine(28, "SY DUAL VCO", [lev, tun, SynthSlot("DEC1", 2), SynthSlot("DET", 4), SynthSlot("DEC2", 6), SynthSlot("BAL", 3, .bipolar), SynthSlot("BND", 7, .bipolar), SynthSlot("CFG", 5)]),
    machine(29, "SY CHIP", [lev, tunFine, SynthSlot("DCY", 2), SynthSlot("OF2", 5), SynthSlot("OF3", 6), SynthSlot("OF4", 7), SynthSlot("WAV", 3), SynthSlot("SPD", 4)]),
    machine(30, "BD ACOUSTIC", [lev, tunFine, dec, SynthSlot("HLD", 5), SynthSlot("SWT", 4), SynthSlot("SWD", 3), SynthSlot("WAV", 7, .list(bdWaves)), SynthSlot("IMP", 6)]),
    machine(31, "SD ACOUSTIC", [lev, tunFine, SynthSlot("BDY", 2), SynthSlot("NOD", 3), SynthSlot("NOL", 5), SynthSlot("HLD", 4), SynthSlot("SWD", 7), SynthSlot("IMP", 6)]),
    machine(32, "SY RAW", [lev, tunFine, SynthSlot("DCY", 2, .decay), SynthSlot("DET", 4, .fineBipolar, fine: true), SynthSlot("NOL", 3),
                            SynthSlot("WAV1", 5, .list(["SIN", "ASIN", "TRI", "SSAW", "ASAW", "SAW", "RING"])), SynthSlot("WAV2", 6, .list(["SINEA", "SSAWA", "SINEB", "SSAWB"])), SynthSlot("BAL", 7, .bipolar)]),
    machine(33, "HH LAB", [lev, SynthSlot("OSC1", 1, .fine, fine: true), dec, SynthSlot("OSC2", 3, .fine, fine: true), SynthSlot("OSC3", 4, .fine, fine: true),
                            SynthSlot("OSC4", 5, .fine, fine: true), SynthSlot("OSC5", 6, .fine, fine: true), SynthSlot("OSC6", 7, .fine, fine: true)]),
].map { ($0.id, $0) })

/// Machines a track may load (manual appendix D); the Rytm ignores a CC 15 value outside this list (seen on CB and BT).
/// - Parameter track: 0–11 (BD…CB).
/// - Returns: machine ids in menu order.
func rytmAllowedMachines(track: Int) -> [Int] {
    let all = [15, 16, 27]
    switch track {
    case 0...3: return [0, 1, 13, 21, 22, 26, 30, 2, 3, 14, 23, 31, 4, 5, 6, 28, 29, 32] + all
    case 4: return [7] + all
    case 5...7: return [8] + all
    case 8, 9: return [9, 17, 10, 18, 24, 33] + all
    default: return [11, 19, 25, 12, 20] + all
    }
}

/// Sampler RLEN values (settings @0x820).
let rytmRecordLengths = ["1", "2", "4", "8", "16", "32", "64", "128", "MAX"]

/// One project sample slot, from the settings dump's slot table (16 bytes per slot from @0x1F; slot 0 = OFF).
struct RytmSampleSlot: Equatable {
    let number: Int
    /// The 16 identity bytes, as hex; the same bytes sit in every sound that plays this slot.
    let identity: String
    /// Bytes 8–11, big-endian: the +Drive file size + 16 (measured on 38 of 38 slots, 2026-10-31).
    let byteSize: Int
    /// Bytes 4–7, big-endian: the +Drive file's hash (measured: equals the hash the +Drive listing reports).
    var driveHash: UInt32 { UInt32(identity.dropFirst(8).prefix(8), radix: 16) ?? 0 }
    /// The +Drive file size (64-byte header + PCM) that, with `driveHash`, names the file.
    var driveFileSize: Int { byteSize - RytmDrive.slotSizeExtra }
    /// PCM bytes: the file size without its 64-byte header.
    var pcmBytes: Int { max(0, driveFileSize - RytmDrive.fileHeaderSize) }
    /// Seconds at 48 kHz, 16-bit mono.
    var seconds: Double { Double(pcmBytes) / 96_000 }
}

/// Used sample slots of the open project.
/// - Parameter settings: decoded settings dump.
func rytmSampleSlots(settings: [UInt8]) -> [RytmSampleSlot] {
    (1..<128).compactMap { slot in
        let start = 0x1F + 16 * slot
        guard settings.count >= start + 16 else { return nil }
        let entry = Array(settings[start..<start + 16])
        guard entry.prefix(4) != [255, 255, 255, 255] else { return nil }
        let size = entry[8..<12].reduce(0) { $0 << 8 | Int($1) }
        return RytmSampleSlot(number: slot, identity: rytmHex(entry), byteSize: size)
    }
}

func rytmHex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }

/// One track's sound out of a decoded kit dump, or nil when the dump is too short.
func rytmTrackSound(kit: [UInt8], track: Int) -> [UInt8]? {
    let start = RytmSoundOffset.kitTracks + RytmSoundOffset.soundSize * track
    guard (0..<12).contains(track), kit.count >= start + RytmSoundOffset.soundSize else { return nil }
    return Array(kit[start..<start + RytmSoundOffset.soundSize])
}

/// Checks the tables against values measured on the Rytm (see RYTM_SAMPLER.md); prints one PASS line.
func rytmSamplerSelfTest() -> String {
    precondition(rytmLFODestinationCodes.count == 42 && rytmLFODestinationNames.count == 42 && Set(rytmLFODestinationCodes).count == 42)
    precondition(rytmMachines.count == 34 && rytmMachines.values.allSatisfy { $0.slots.count == 8 })
    // SY DUAL VCO: CC 19 → slot 6, 20 → 4, 21 → 8, 22 → 5, 23 → 7 (measured on SD).
    let dual = rytmMachines[28]!.slots.map { $0?.cc }
    precondition(dual == [16, 17, 18, 20, 22, 19, 23, 21], "SY DUAL VCO slot → CC order")
    // UT NOISE: CC 19 → slot 8, 20 → 7, 21 → 5, 22 → 4, 23 → 6 (measured on BT, LT and OH).
    precondition(rytmMachines[15]!.slots.map { $0?.cc } == [16, 17, 18, 22, 21, 23, 20, 19], "UT NOISE slot → CC order")
    for machine in rytmMachines.values {
        let ccs = machine.slots.compactMap { $0?.cc }
        precondition(Set(ccs).count == ccs.count, "\(machine.name): one CC per slot")
    }
    var sound = [UInt8](repeating: 0, count: 162)
    sound[0x36] = 9; sound[0x37] = 98; sound[0x64] = 23; sound[0x6C] = 127; sound[0x6D] = 254
    let end = rytmSampleParams[5], dest = rytmLFOParams[3], depth = rytmLFOParams[7]
    precondition(end.value(in: sound) == 9 * 128 + 49, "END: dump LSB = NRPN LSB × 2 (sent 9/49 → 09 62)")
    precondition(end.messages(value: 9 * 128 + 49, channel: 1) == [0xB1, 99, 1, 0xB1, 98, 13, 0xB1, 6, 9, 0xB1, 38, 49])
    precondition(dest.value(in: sound) == 25 && dest.display(25) == "FLT ENV" && dest.messages(value: 25, channel: 1) == [0xB1, 105, 25], "CC 105 25 → code 23")
    precondition(depth.display(depth.value(in: sound)) == "+127.98")
    precondition(rytmSampleParams[0].messages(value: 200, channel: 2) == [0xB2, 24, 88], "TUN clamps to ±24")
    precondition(rytmSampleParams[3].display(0) == "OFF" && rytmAmpParams[2].display(127) == "INF" && rytmFilterParams[6].display(3) == "HP1")
    precondition(rytmAllowedMachines(track: 4) == [7, 15, 16, 27] && rytmAllowedMachines(track: 11).contains(12) && !rytmAllowedMachines(track: 11).contains(9))
    var settings = [UInt8](repeating: 255, count: 0x827)
    let entry: [UInt8] = [0, 0, 2, 0xC2, 0xF0, 0x27, 0xC3, 0x41, 0, 2, 0xEE, 0x50, 0, 0, 7, 0x92]
    settings.replaceSubrange((0x1F + 16 * 21)..<(0x1F + 16 * 22), with: entry)
    let slots = rytmSampleSlots(settings: settings)
    precondition(slots.count == 1 && slots[0].number == 21 && slots[0].byteSize == 192_080 && slots[0].seconds == 2)
    precondition(slots[0].driveHash == 0xF027C341 && slots[0].driveFileSize == 192_064 && RytmDriveLink.key(slots[0]) == "F027C341-192064", "slot → +Drive key")
    return "PASS Rytm sampler: 34 machines, CC/NRPN encode, LFO DEST table, slot table"
}
