import Foundation

// Octatrack remote control over stock 1.40C MIDI (OCTABAM1 needs no extra module).
// Numbers from the manual's Appendix C.7 / C.8 and ~/Documents/Research/reports/octatrack_midi_map.csv.

/// The five TRACK PARAMETER main pages; each owns six knobs A–F on consecutive CCs.
enum OctaRemotePage: Int, CaseIterable {
    case src, amp, lfo, fx1, fx2
    var title: String { ["SRC", "AMP", "LFO", "FX1", "FX2"][rawValue] }
    /// CC of knob A; knobs B–F follow.
    var firstCC: UInt8 { UInt8(16 + rawValue * 6) }
    /// Screen labels for Flex/Static machines and generic effect slots; the real effect is unknown without the bank file.
    var knobLabels: [String] {
        switch self {
        case .src: return ["PTCH", "STRT", "LEN", "RATE", "RTRG", "RTIM"]
        case .amp: return ["ATK", "HOLD", "REL", "VOL", "BAL", "—"]
        case .lfo: return ["SPD1", "SPD2", "SPD3", "DEP1", "DEP2", "DEP3"]
        case .fx1, .fx2: return (1...6).map { "\(title).\($0)" }
        }
    }
    /// The page whose knob block holds `cc`, with the knob index.
    static func locate(cc: UInt8) -> (page: OctaRemotePage, knob: Int)? {
        guard (16...45).contains(cc) else { return nil }
        let offset = Int(cc) - 16
        return (OctaRemotePage(rawValue: offset / 6)!, offset % 6)
    }
}

/// Audio-track CCs outside the knob pages.
enum OctaRemoteCC {
    static let level: UInt8 = 46, crossfader: UInt8 = 48, mute: UInt8 = 49, solo: UInt8 = 50, cue: UInt8 = 51
    static let sceneA: UInt8 = 55, sceneB: UInt8 = 56, sendRequest: UInt8 = 61, bankSelect: UInt8 = 0
}

/// What the 16 trig keys do, as the hardware's trig modes.
enum OctaRemoteTrigMode: Int, CaseIterable {
    /// TRACKS mode: trig 1–8 play tracks (notes 24–31), trig 9–16 trigger their samples (notes 36–43).
    case tracks
    /// [PTN]+[TRIG]: pattern 1–16 of the selected bank.
    case pattern
    /// [BANK]+[TRIG]: bank A–P.
    case bank
    /// Quick mute: trig 1–8 toggle track mutes.
    case mute
    /// [SCENE A] / [SCENE B] + [TRIG]: assign scene 1–16.
    case sceneA, sceneB
    var title: String { ["TRACKS", "PTN", "BANK", "MUTE", "SCN A", "SCN B"][rawValue] }
}

/// MIDI routing on the Octatrack side (PROJECT > MIDI > CHANNELS / SYNC).
struct OctaRemoteChannels: Equatable {
    /// TRIG CHANNEL per audio track, 1–16, or nil when OFF on the unit.
    var tracks: [Int?] = (1...8).map { $0 }
    /// AUTO CHANNEL: addresses whichever track is active on the unit.
    var auto = 10
    /// Program Change receive channel; the auto channel also works outside MIDI mode.
    var program = 10
    /// Channel that addresses `track`: its TRIG CHANNEL, else the auto channel (which only reaches the unit's active track).
    func channel(for track: Int) -> Int { tracks[track] ?? auto }
    /// Track a received channel belongs to; the auto channel maps to the remote's selected track.
    func track(for channel: Int, selected: Int) -> Int? {
        if let index = tracks.firstIndex(where: { $0 == channel }) { return index }
        return channel == auto ? selected : nil
    }
}

/// Raw MIDI byte builders; channels are 1-based, as on the Octatrack's screens.
enum OctaRemoteMessage {
    static func cc(_ number: UInt8, _ value: Int, channel: Int) -> [UInt8] {
        [0xB0 | UInt8((channel - 1) & 0x0F), number & 0x7F, UInt8(max(0, min(127, value)))]
    }
    static func note(_ note: UInt8, on: Bool, channel: Int) -> [UInt8] {
        [(on ? 0x90 : 0x80) | UInt8((channel - 1) & 0x0F), note & 0x7F, on ? 100 : 0]
    }
    /// Bank half (CC 0: A–H = 0, I–P = 1) then the Program Change for `bank` 0–15, `pattern` 0–15.
    static func pattern(bank: Int, pattern: Int, channel: Int) -> [UInt8] {
        let status = UInt8((channel - 1) & 0x0F)
        return cc(OctaRemoteCC.bankSelect, bank / 8, channel: channel) + [0xC0 | status, UInt8((bank % 8) * 16 + pattern)]
    }
    /// Bank 0–15 and pattern 0–15 named by a received Program Change in the current bank half.
    static func pattern(program: UInt8, half: Int) -> (bank: Int, pattern: Int) { (half * 8 + Int(program) / 16, Int(program) % 16) }
    /// Note of trig key 0–15 in TRACKS mode.
    static func tracksNote(trig: Int) -> UInt8 { UInt8(trig < 8 ? 24 + trig : 36 + trig - 8) }
    static func patternName(bank: Int, pattern: Int) -> String {
        "\(Character(UnicodeScalar(UInt8(65 + bank))))\(String(format: "%02d", pattern + 1))"
    }
}

/// A complete channel message decoded from the Octatrack's MIDI stream.
enum OctaRemoteIncoming: Equatable {
    case control(channel: Int, number: UInt8, value: UInt8)
    case program(channel: Int, number: UInt8)
}

/// Running-status channel-message parser; realtime and SysEx bytes are skipped.
struct OctaRemoteParser {
    private var status: UInt8 = 0
    private var data: [UInt8] = []
    private var inSysEx = false
    mutating func receive(_ byte: UInt8) -> OctaRemoteIncoming? {
        if byte >= 0xF8 { return nil }
        if byte == 0xF0 { inSysEx = true; return nil }
        if byte == 0xF7 { inSysEx = false; return nil }
        if inSysEx { return nil }
        if byte & 0x80 != 0 { status = byte < 0xF0 ? byte : 0; data.removeAll(); return nil }
        guard status != 0 else { return nil }
        data.append(byte)
        let kind = status & 0xF0, channel = Int(status & 0x0F) + 1
        let length = kind == 0xC0 || kind == 0xD0 ? 1 : 2
        guard data.count == length else { return nil }
        defer { data.removeAll() }
        switch kind {
        case 0xB0: return .control(channel: channel, number: data[0], value: data[1])
        case 0xC0: return .program(channel: channel, number: data[0])
        default: return nil
        }
    }
}

/// What the remote believes the Octatrack holds. Stock firmware reports only panel knob turns, the crossfader,
/// scene keys and pattern changes, so values the unit never sent are the last ones the remote sent (or unknown).
struct OctaRemoteState {
    var selectedTrack = 0
    var page = OctaRemotePage.src
    var trigMode = OctaRemoteTrigMode.tracks
    /// knobs[track][page][knob], nil = never seen.
    var knobs: [[[Int?]]] = Array(repeating: Array(repeating: Array(repeating: nil, count: 6), count: 5), count: 8)
    var levels: [Int?] = Array(repeating: nil, count: 8)
    var muted: [Bool] = Array(repeating: false, count: 8)
    var crossfader = 0
    var sceneA = 0, sceneB = 8
    var bank = 0, pattern = 0
    /// Bank half implied by the last CC 0 seen, so an incoming Program Change names the right bank.
    var bankHalf = 0

    /// Applies one message from the unit.
    /// - Returns: true when something visible changed.
    @discardableResult mutating func apply(_ message: OctaRemoteIncoming, channels: OctaRemoteChannels) -> Bool {
        switch message {
        case let .program(channel, number):
            guard channel == channels.program else { return false }
            (bank, pattern) = OctaRemoteMessage.pattern(program: number, half: bankHalf)
            return true
        case let .control(channel, number, value):
            let value = Int(value)
            switch number {
            case OctaRemoteCC.crossfader: crossfader = value; return true
            case OctaRemoteCC.sceneA: sceneA = min(15, value); return true
            case OctaRemoteCC.sceneB: sceneB = min(15, value); return true
            case OctaRemoteCC.bankSelect where channel == channels.program: bankHalf = min(1, value); return false
            default: break
            }
            guard let track = channels.track(for: channel, selected: selectedTrack) else { return false }
            if let (page, knob) = OctaRemotePage.locate(cc: number) { knobs[track][page.rawValue][knob] = value; return true }
            switch number {
            case OctaRemoteCC.level: levels[track] = value
            case OctaRemoteCC.mute: muted[track] = value > 0
            default: return false
            }
            return true
        }
    }
}

/// Offline checks for the self-test; never touches CoreMIDI.
/// - Returns: the PASS line.
func octaRemoteSelfTest() -> String {
    precondition(OctaRemotePage.fx2.firstCC == 40 && OctaRemotePage.locate(cc: 33)! == (.lfo, 5) && OctaRemotePage.locate(cc: 46) == nil)
    precondition(OctaRemoteMessage.cc(16, 200, channel: 1) == [0xB0, 16, 127], "CC clamps and uses channel 1 = nibble 0")
    precondition(OctaRemoteMessage.note(24, on: true, channel: 10) == [0x99, 24, 100])
    precondition(OctaRemoteMessage.pattern(bank: 9, pattern: 3, channel: 10) == [0xB9, 0, 1, 0xC9, 19], "J04 = CC0 1, PC 19")
    precondition(OctaRemoteMessage.pattern(program: 19, half: 1) == (9, 3) && OctaRemoteMessage.patternName(bank: 9, pattern: 3) == "J04")
    precondition((0..<16).map(OctaRemoteMessage.tracksNote) == Array(24...31) + Array(36...43))
    var channels = OctaRemoteChannels()
    precondition(channels.channel(for: 2) == 3 && channels.track(for: 10, selected: 5) == 5 && channels.track(for: 12, selected: 0) == nil)
    channels.tracks[2] = nil
    precondition(channels.channel(for: 2) == 10, "a track with TRIG CHANNEL OFF falls back to the auto channel")
    var parser = OctaRemoteParser()
    let stream: [UInt8] = [0xB1, 17, 90, 0xF8, 18, 5, 0xF0, 1, 2, 0xF7, 0xC9, 4]
    let decoded = stream.compactMap { parser.receive($0) }
    precondition(decoded == [.control(channel: 2, number: 17, value: 90), .control(channel: 2, number: 18, value: 5), .program(channel: 10, number: 4)],
                 "running status survives clock and SysEx")
    var state = OctaRemoteState()
    channels = OctaRemoteChannels()
    decoded.forEach { state.apply($0, channels: channels) }
    precondition(state.knobs[1][0][1] == 90 && state.knobs[1][0][2] == 5 && state.bank == 0 && state.pattern == 4)
    state.selectedTrack = 6
    state.apply(.control(channel: 10, number: 49, value: 127), channels: channels)
    state.apply(.control(channel: 3, number: 46, value: 77), channels: channels)
    precondition(state.muted[6] && state.levels[2] == 77, "auto channel lands on the selected track")
    return "PASS: Octatrack Remote: page CCs 16–45, pattern = CC0 + PC, TRACKS notes, channel fallback, feedback parsing"
}
