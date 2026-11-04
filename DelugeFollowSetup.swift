import Foundation

// Turns MIDI Follow on from the Mac. A factory Deluge ships with every Follow channel unset (256), so it ignores every CC and
// note the app sends. The firmware keeps those settings in SETTINGS/MIDIFollow.XML and reads it once at power-on
// (src/deluge/deluge.cpp → midi_follow.cpp `readDefaultsFromFile`), so the app rewrites that file over the stock JSON file sysex
// (storage/smsysex.cpp `open` write:1 → `write` blocks → `close`) and the user power-cycles the Deluge. The untouched file is
// first copied to the card as MIDIFollow-before-DLG.XML. SELECT KIT ROW lives in flash, not here: it stays a menu setting.

enum DelugeFollowSetup {
    static let backupPath = "/SETTINGS/MIDIFollow-before-DLG.XML"
    /// Raw bytes per `write` block; packed to 7 bits it stays far below the firmware's 1024-byte block buffer.
    static let writeBlockSize = 512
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

/// Packs bytes as the `write` request expects (smsysex.cpp `unpack_7bit_to_8bit`): per 7 bytes, one byte of high bits first.
func packDelugeFileBlock(_ bytes: [UInt8]) -> [UInt8] {
    var packed: [UInt8] = []
    for start in stride(from: 0, to: bytes.count, by: 7) {
        let group = bytes[start..<min(start + 7, bytes.count)]
        var high: UInt8 = 0
        for (bit, byte) in group.enumerated() where byte & 0x80 != 0 { high |= 1 << bit }
        packed += [high] + group.map { $0 & 0x7F }
    }
    return packed
}

/// `F0 00 21 7B 01 04 <seq> {"write":{…}} 00 <7-bit data> F7`.
func delugeWriteRequest(fid: Int, addr: Int, bytes: [UInt8], seq: UInt8) -> [UInt8] {
    let json = "{\"write\":{\"fid\":\(fid),\"addr\":\(addr),\"size\":\(bytes.count)}}"
    return Array(delugeJSONRequest(json, seq: seq).dropLast()) + [0] + packDelugeFileBlock(bytes) + [0xF7]
}

/// Writes one card file: open for write (truncates), write blocks, close. Calls `done` with nil on success or the reason.
final class DelugeFileWriter {
    private let send: ([UInt8]) -> Bool
    private let path: String, bytes: [UInt8]
    private let done: (String?) -> Void
    private var seq: UInt8 = 0
    private var fileID = 0, written = 0
    private var timeout: Timer?
    private var finished = false

    /// - Parameters:
    ///   - send: delivers one sysex message to the Deluge; false when it is not connected.
    ///   - path: card path, e.g. "/SETTINGS/MIDIFollow.XML".
    ///   - done: called once, with nil when the whole file was written and closed.
    init(path: String, bytes: [UInt8], send: @escaping ([UInt8]) -> Bool, done: @escaping (String?) -> Void) {
        self.path = path; self.bytes = bytes; self.send = send; self.done = done
    }

    func start() { request(delugeJSONRequest("{\"open\":{\"path\":\"\(path)\",\"write\":1}}", seq: nextSeq())) }

    /// Takes any sysex from the Deluge; only replies to this writer's last request are used.
    func receive(_ message: [UInt8]) {
        guard !finished else { return }
        if let reply = parseDelugeJSONReply(message, key: "^open"), reply.seq == seq {
            guard (reply.body["err"] as? Int ?? 1) == 0, let fid = reply.body["fid"] as? Int, fid != 0 else {
                return finish("The Deluge could not open \(path) for writing (is the card write-protected?).")
            }
            fileID = fid
            writeNext()
        } else if let reply = parseDelugeJSONReply(message, key: "^write"), reply.seq == seq {
            let size = reply.body["size"] as? Int ?? 0
            guard (reply.body["err"] as? Int ?? 1) == 0, size > 0 else { return finish("Writing \(path) failed.") }
            written += size
            writeNext()
        } else if let reply = parseDelugeJSONReply(message, key: "^close"), reply.seq == seq {
            fileID = 0
            finish((reply.body["err"] as? Int ?? 1) == 0 ? nil : "Closing \(path) failed.")
        }
    }

    private func writeNext() {
        guard written < bytes.count else {
            return request(delugeJSONRequest("{\"close\":{\"fid\":\(fileID)}}", seq: nextSeq()))
        }
        let block = Array(bytes[written..<min(written + DelugeFollowSetup.writeBlockSize, bytes.count)])
        request(delugeWriteRequest(fid: fileID, addr: written, bytes: block, seq: nextSeq()))
    }
    private func nextSeq() -> UInt8 { seq = seq % 7 + 1; return seq }
    private func request(_ message: [UInt8]) {
        guard send(message) else { return finish("Deluge MIDI not found.") }
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: DelugeFollowFile.replyTimeout, repeats: false) { [weak self] _ in
            self?.finish("The Deluge did not answer the card write.")
        }
    }
    private func finish(_ error: String?) {
        guard !finished else { return }
        finished = true
        timeout?.invalidate()
        if error != nil, fileID != 0 { _ = send(delugeJSONRequest("{\"close\":{\"fid\":\(fileID)}}", seq: nextSeq())) }
        done(error)
    }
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
    private let send: ([UInt8]) -> Bool
    private var writer: DelugeFileWriter?

    /// - Parameter send: delivers one sysex message to the Deluge; false when it is not connected.
    init(send: @escaping ([UInt8]) -> Bool) { self.send = send }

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
    func receive(_ message: [UInt8]) { writer?.receive(message) }

    private func write(_ path: String, _ bytes: [UInt8], step: String, then next: @escaping () -> Void) {
        state = .writing(step)
        writer = DelugeFileWriter(path: path, bytes: bytes, send: send) { [weak self] error in
            self?.writer = nil
            if let error { self?.state = .failed(error) } else { next() }
        }
        writer?.start()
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
    let bytes: [UInt8] = Array("é<a>".utf8) + [0xFF, 0x00, 0x80, 0x7F, 0x01]
    precondition(unpackDelugeFileBlock(packDelugeFileBlock(bytes)) == bytes, "7-bit pack round-trips")

    var sent: [[UInt8]] = [], result: String?? = .none
    let payload = Array(repeating: UInt8(ascii: "x"), count: DelugeFollowSetup.writeBlockSize + 10)
    let writer = DelugeFileWriter(path: "/T.XML", bytes: payload, send: { sent.append($0); return true }) { result = .some($0) }
    func reply(_ json: String) { writer.receive([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, sent.last![6]] + Array(json.utf8) + [0xF7]) }
    writer.start()
    precondition(String(decoding: sent[0], as: UTF8.self).contains("\"write\":1"), "opens for write")
    reply("{\"^open\":{\"fid\":4,\"size\":0,\"err\":0}}")
    reply("{\"^write\":{\"fid\":4,\"addr\":0,\"size\":\(DelugeFollowSetup.writeBlockSize),\"err\":0}}")
    precondition(String(decoding: sent[2], as: UTF8.self).contains("\"addr\":\(DelugeFollowSetup.writeBlockSize),\"size\":10"), "2nd block")
    reply("{\"^write\":{\"fid\":4,\"addr\":512,\"size\":10,\"err\":0}}")
    precondition(String(decoding: sent[3], as: UTF8.self).contains("\"close\":{\"fid\":4}"), "closes after the last block")
    reply("{\"^close\":{\"fid\":4,\"err\":0}}")
    precondition(result == .some(nil), "reports success once closed")

    var paths: [String] = []
    sent = []
    let enabler = DelugeFollowEnabler { message in
        sent.append(message)
        let text = String(decoding: message, as: UTF8.self)
        if let range = text.range(of: #"(?<="path":")[^"]+"#, options: .regularExpression) { paths.append(String(text[range])) }
        return true
    }
    func answer(_ json: String) { enabler.receive([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, sent.last![6]] + Array(json.utf8) + [0xF7]) }
    enabler.enable(file: Array(xml.utf8), channel: 15)
    for _ in 0..<2 {
        answer("{\"^open\":{\"fid\":3,\"size\":0,\"err\":0}}")
        answer("{\"^write\":{\"fid\":3,\"addr\":0,\"size\":\(xml.utf8.count),\"err\":0}}")
        answer("{\"^close\":{\"fid\":3,\"err\":0}}")
    }
    precondition(paths == [DelugeFollowSetup.backupPath, DelugeFollowFile.path] && enabler.state == .needsRestart, "backup first, then file")
    enabler.deviceRestarted()
    precondition(enabler.state == .idle, "a reconnect means the Deluge restarted on the new file")
    return "PASS: Deluge MIDI Follow setup: A/feedback/popup edit, 7-bit write blocks, open/write/close sequence"
}
