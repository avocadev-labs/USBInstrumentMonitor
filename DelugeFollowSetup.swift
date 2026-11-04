import Foundation

// Turns MIDI Follow on from the Mac. A factory Deluge ships with every Follow channel unset (256), so it ignores every CC and
// note the app sends. The firmware keeps those settings in SETTINGS/MIDIFollow.XML and reads it once at power-on
// (src/deluge/deluge.cpp → midi_follow.cpp `readDefaultsFromFile`), so the app rewrites that file over the stock JSON file sysex
// (storage/smsysex.cpp `open` write:1 → `write` blocks → `close`) and the user power-cycles the Deluge. The untouched file is
// first copied to the card as MIDIFollow-before-DLG.XML. SELECT KIT ROW lives in flash, not here: it stays a menu setting.

enum DelugeFollowSetup {
    static let backupPath = "/SETTINGS/MIDIFollow-before-DLG.XML"
}

/// The file with channel A set to `channel`, feedback on A and the parameter popup on; the rest is kept byte for byte.
/// Returns nil when the file lacks one of those tags, so a file the app doesn't recognise is never written.
func delugeFollowEnabledXML(_ xml: String, channel: Int) -> String? {
    let edits = [(#"(<channels>\s*<a>\s*<channel>)\d+(</channel>)"#, "\(channel)"),
                 (#"(<feedback>\s*<channel>)[a-z_]+(</channel>)"#, "a"),
                 (#"(<popup>)[a-z]+(</popup>)"#, "enabled")]
    var result = xml
    for (pattern, value) in edits {
        guard let range = result.range(of: pattern, options: .regularExpression) else { return nil }
        let match = String(result[range])
        let replaced = match.replacingOccurrences(of: pattern, with: "$1\(value)$2", options: .regularExpression)
        result.replaceSubrange(range, with: replaced)
    }
    return result
}

/// The ENABLE MIDI FOLLOW action: backup, then the enabled file. The Deluge applies it at its next power-on.
final class DelugeFollowEnabler {
    enum State: Equatable {
        case idle, writing(String)
        /// Written; the Deluge still runs on the old settings until it is switched off and on.
        case needsRestart
        case failed(String)
    }
    var changed: (() -> Void)?
    private(set) var state = State.idle { didSet { changed?() } }
    private let card: DelugeCard

    init(card: DelugeCard) { self.card = card }

    /// - Parameters:
    ///   - file: MIDIFollow.XML as read from the card.
    ///   - channel: the channel this Mac sends on, set as Follow channel A.
    func enable(file: [UInt8], channel: Int) {
        if case .writing = state { return }
        guard let enabled = delugeFollowEnabledXML(String(decoding: file, as: UTF8.self), channel: channel) else {
            return state = .failed("This MIDIFollow.XML has no channel A / feedback / popup tags; set MIDI-FOLLOW on the Deluge.")
        }
        write(DelugeFollowSetup.backupPath, file, step: "Saving a backup on the card…") { [weak self] in
            self?.write(DelugeFollowFile.path, Array(enabled.utf8), step: "Writing MIDI Follow channel A = \(channel)…") {
                self?.state = .needsRestart
            }
        }
    }
    /// The Deluge reconnected (it was switched off and on): what was written is now in use.
    func deviceRestarted() { if state == .needsRestart { state = .idle } }

    private func write(_ path: String, _ bytes: [UInt8], step: String, then next: @escaping () -> Void) {
        state = .writing(step)
        card.write(path, bytes: bytes) { [weak self] error in
            if let error { self?.state = .failed(error.message) } else { next() }
        }
    }
}

/// Edit, packing and the open/write/close sequence; returns one PASS line.
func delugeFollowSetupSelfTest() -> String {
    let xml = """
    <defaults><cc_mappings><lpfFrequency>74</lpfFrequency></cc_mappings><settings><channels><a>
    <channel>256</channel></a><b><channel>256</channel></b></channels><feedback><channel>none</channel>
    <automation>disabled</automation></feedback><display_param><popup>disabled</popup></display_param></settings></defaults>
    """
    guard let enabled = delugeFollowEnabledXML(xml, channel: 15), let config = parseDelugeFollowXML(Data(enabled.utf8)) else {
        preconditionFailure("enables the factory file")
    }
    precondition(config.channelA == 15 && config.channels["b"] == nil && config.feedsBackOnA, "A = 15, B untouched, feedback A")
    precondition(enabled.contains("<popup>enabled</popup>") && enabled.contains("<automation>disabled</automation>"), "popup on")
    precondition(delugeFollowEnabledXML("<defaults/>", channel: 15) == nil, "unknown file is refused")

    var paths: [String] = []
    var sent: [[UInt8]] = []
    let card = DelugeCard { message in
        sent.append(message)
        let text = String(decoding: message, as: UTF8.self)
        if let range = text.range(of: #"(?<="path":")[^"]+"#, options: .regularExpression) { paths.append(String(text[range])) }
        return true
    }
    let enabler = DelugeFollowEnabler(card: card)
    func answer(_ json: String) { card.receive([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, sent.last![6]] + Array(json.utf8) + [0xF7]) }
    enabler.enable(file: Array(xml.utf8), channel: 15)
    for _ in 0..<2 {
        answer("{\"^open\":{\"fid\":3,\"size\":0,\"err\":0}}")
        answer("{\"^write\":{\"fid\":3,\"addr\":0,\"size\":\(xml.utf8.count),\"err\":0}}")
        answer("{\"^close\":{\"fid\":3,\"err\":0}}")
    }
    precondition(paths == [DelugeFollowSetup.backupPath, DelugeFollowFile.path] && enabler.state == .needsRestart, "backup first, then file")
    enabler.deviceRestarted()
    precondition(enabler.state == .idle, "a reconnect means the Deluge restarted on the new file")
    return "PASS: Deluge MIDI Follow setup: A/feedback/popup edit, backup first, then the file, applied at the next power-on"
}
