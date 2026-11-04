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
    /// PROG CH SEND channel the unit announces pattern changes on; nil = the unit's AUTO setting.
    var programSend: Int?
    /// Where incoming pattern changes are expected. AUTO on the unit = "the first MIDI channel used by the audio tracks, and
    /// not used by any of the MIDI tracks" (manual 8.7.2); MIDI-track channels are unknown here, so the lowest track channel.
    var programSendChannel: Int { programSend ?? tracks.compactMap { $0 }.min() ?? auto }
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

/// A complete message decoded from the Octatrack's MIDI stream.
enum OctaRemoteIncoming: Equatable {
    case control(channel: Int, number: UInt8, value: UInt8)
    case program(channel: Int, number: UInt8)
    /// Trig-key notes the unit plays out (TRACKS mode); shown in the monitor only.
    case note(channel: Int, number: UInt8, velocity: UInt8, on: Bool)
    /// Start (0xFA), Continue (0xFB) or Stop (0xFC); clock ticks are counted by the link, never decoded one by one.
    case transport(UInt8)

    /// One monitor line, e.g. "ch10 CC48 = 64".
    var text: String {
        switch self {
        case let .control(channel, number, value): return "ch\(channel) CC\(number) = \(value)"
        case let .program(channel, number): return "ch\(channel) PC \(number)"
        case let .note(channel, number, velocity, on): return "ch\(channel) NOTE \(on ? "ON" : "OFF") \(number)\(on ? " v\(velocity)" : "")"
        case let .transport(byte): return [0xFA: "START", 0xFB: "CONTINUE", 0xFC: "STOP"][byte] ?? "REALTIME"
        }
    }
}

/// Running-status parser; clock, other realtime bytes and SysEx are skipped.
struct OctaRemoteParser {
    private var status: UInt8 = 0
    private var data: [UInt8] = []
    private var inSysEx = false
    mutating func receive(_ byte: UInt8) -> OctaRemoteIncoming? {
        if (0xFA...0xFC).contains(byte) { return .transport(byte) }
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
        case 0x80, 0x90: return .note(channel: channel, number: data[0], velocity: data[1], on: kind == 0x90 && data[1] > 0)
        default: return nil
        }
    }
    /// Every message in `bytes`, e.g. to log what the remote sent.
    static func decode(_ bytes: [UInt8]) -> [OctaRemoteIncoming] {
        var parser = OctaRemoteParser()
        return bytes.compactMap { parser.receive($0) }
    }
}

/// The last messages in and out, newest last, for the remote's MON screen.
struct OctaMIDILog {
    struct Entry: Equatable { let outgoing: Bool; let text: String }
    static let capacity = 64
    private(set) var entries: [Entry] = []
    mutating func add(_ message: OctaRemoteIncoming, outgoing: Bool) {
        entries.append(Entry(outgoing: outgoing, text: message.text))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }
}

/// One value the remote shows, as a key for where that value came from.
enum OctaRemoteValue: Hashable {
    case knob(track: Int, page: Int, knob: Int), level(track: Int), mute(track: Int), crossfader, sceneA, sceneB, pattern
}

/// What the remote believes the Octatrack holds. Stock firmware reports only panel knob turns, the crossfader,
/// scene keys and pattern changes, so values the unit never sent are the last ones the remote sent (or unknown);
/// `confirmed` tells the two apart so the panel never shows a sent value as the unit's state.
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
    /// Values whose shown number was reported by the unit itself.
    private(set) var confirmed: Set<OctaRemoteValue> = []
    /// When the remote last sent each value; a unit message for it inside `echoWindow` is an echo (a CC FEEDBACK
    /// firmware answers once) or a stale value racing the drag, and never moves the control back.
    private var sentAt: [OctaRemoteValue: TimeInterval] = [:]
    static let echoWindow: TimeInterval = 0.25

    /// Records that the remote sent `value`: the shown number is now ours, not confirmed by the unit.
    mutating func noteSent(_ value: OctaRemoteValue, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        confirmed.remove(value); sentAt[value] = time
    }
    func isConfirmed(_ value: OctaRemoteValue) -> Bool { confirmed.contains(value) }

    /// Applies one message from the unit.
    /// - Parameters:
    ///   - channels: the unit's channel setup.
    ///   - sceneOffset: CC 55/56 value of scene 1.
    ///   - time: arrival time, for the echo guard.
    /// - Returns: true when something visible changed.
    @discardableResult mutating func apply(_ message: OctaRemoteIncoming, channels: OctaRemoteChannels, sceneOffset: Int = 0,
                                           at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let (key, value) = resolve(message, channels: channels, sceneOffset: sceneOffset) else { return false }
        if let sent = sentAt[key], time - sent < Self.echoWindow { return false }
        set(key, value)
        confirmed.insert(key)
        return true
    }
    /// The value a message reports, or nil when it addresses nothing the remote shows (CC 0 only updates `bankHalf`).
    private mutating func resolve(_ message: OctaRemoteIncoming, channels: OctaRemoteChannels, sceneOffset: Int) -> (OctaRemoteValue, Int)? {
        switch message {
        case .note, .transport: return nil
        case let .program(channel, number):
            guard channel == channels.programSendChannel else { return nil }
            let (bank, pattern) = OctaRemoteMessage.pattern(program: number, half: bankHalf)
            return (.pattern, bank * 16 + pattern)
        case let .control(channel, number, raw):
            let value = Int(raw)
            switch number {
            case OctaRemoteCC.crossfader: return (.crossfader, value)
            case OctaRemoteCC.sceneA: return (.sceneA, max(0, min(15, value - sceneOffset)))
            case OctaRemoteCC.sceneB: return (.sceneB, max(0, min(15, value - sceneOffset)))
            case OctaRemoteCC.bankSelect where channel == channels.programSendChannel: bankHalf = min(1, value); return nil
            default: break
            }
            guard let track = channels.track(for: channel, selected: selectedTrack) else { return nil }
            if let (page, knob) = OctaRemotePage.locate(cc: number) { return (.knob(track: track, page: page.rawValue, knob: knob), value) }
            switch number {
            case OctaRemoteCC.level: return (.level(track: track), value)
            case OctaRemoteCC.mute: return (.mute(track: track), value > 0 ? 1 : 0)
            default: return nil
            }
        }
    }
    private mutating func set(_ key: OctaRemoteValue, _ value: Int) {
        switch key {
        case let .knob(track, page, knob): knobs[track][page][knob] = value
        case let .level(track): levels[track] = value
        case let .mute(track): muted[track] = value != 0
        case .crossfader: crossfader = value
        case .sceneA: sceneA = value
        case .sceneB: sceneB = value
        case .pattern: (bank, pattern) = (value / 16, value % 16)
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
    precondition(channels.programSendChannel == 1, "PROG CH SEND AUTO = lowest audio-track channel")
    decoded.forEach { state.apply($0, channels: channels) }
    precondition(state.pattern == 0, "a PC on the receive channel is not the unit's pattern report")
    channels.programSend = 10
    decoded.forEach { state.apply($0, channels: channels) }
    precondition(state.knobs[1][0][1] == 90 && state.knobs[1][0][2] == 5 && state.bank == 0 && state.pattern == 4)
    state.selectedTrack = 6
    state.apply(.control(channel: 10, number: 49, value: 127), channels: channels)
    state.apply(.control(channel: 3, number: 46, value: 77), channels: channels)
    precondition(state.muted[6] && state.levels[2] == 77, "auto channel lands on the selected track")
    var allOff = OctaRemoteChannels(); allOff.tracks = Array(repeating: nil, count: 8)
    precondition(allOff.programSendChannel == 10, "no track channels: pattern reports expected on the auto channel")
    return "PASS: Octatrack Remote: page CCs 16–45, pattern = CC0 + PC on PROG CH SEND, TRACKS notes, channel fallback, feedback parsing"
}

/// Offline checks of where shown values come from, the echo guard, scene offsets and the MIDI monitor log.
/// - Returns: the PASS line.
func octaRemoteSyncSelfTest() -> String {
    let channels = OctaRemoteChannels()
    var state = OctaRemoteState()
    state.knobs[0][0][0] = 40; state.noteSent(.knob(track: 0, page: 0, knob: 0), at: 100)
    precondition(!state.isConfirmed(.knob(track: 0, page: 0, knob: 0)), "a sent value is never shown as the unit's state")
    precondition(!state.apply(.control(channel: 1, number: 16, value: 12), channels: channels, at: 100.1) && state.knobs[0][0][0] == 40,
                 "a unit message inside the echo window never moves the control back")
    precondition(state.apply(.control(channel: 1, number: 16, value: 12), channels: channels, at: 101) && state.knobs[0][0][0] == 12
                 && state.isConfirmed(.knob(track: 0, page: 0, knob: 0)), "a later unit value wins and is confirmed")
    state.apply(.control(channel: 4, number: OctaRemoteCC.sceneA, value: 1), channels: channels, sceneOffset: 1)
    state.apply(.control(channel: 4, number: OctaRemoteCC.sceneB, value: 16), channels: channels, sceneOffset: 1)
    precondition(state.sceneA == 0 && state.sceneB == 15, "incoming scene values subtract the same offset outgoing ones add")
    state.apply(.control(channel: 9, number: OctaRemoteCC.crossfader, value: 99), channels: channels)
    precondition(state.crossfader == 99 && state.isConfirmed(.crossfader), "crossfader is accepted on any channel")
    precondition(!state.apply(.note(channel: 1, number: 24, velocity: 100, on: true), channels: channels) && !state.apply(.transport(0xFA), channels: channels))
    let sent = OctaRemoteParser.decode([0xB9, 48, 64, 0xF8, 0xFA, 0x90, 24, 0, 0xC8, 3])
    precondition(sent.map(\.text) == ["ch10 CC48 = 64", "START", "ch1 NOTE OFF 24", "ch9 PC 3"], "note-on velocity 0 = off; clock skipped")
    var log = OctaMIDILog()
    (0..<70).forEach { log.add(.control(channel: 1, number: 46, value: UInt8($0)), outgoing: $0 % 2 == 0) }
    precondition(log.entries.count == OctaMIDILog.capacity && log.entries.last == .init(outgoing: false, text: "ch1 CC46 = 69"))
    return "PASS: Octatrack sync: sent ≠ confirmed, 250 ms echo guard, scene offset both ways, XF any channel, monitor log"
}
