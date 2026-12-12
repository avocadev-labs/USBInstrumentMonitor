import Foundation

// What the Deluge itself is set to listen and answer on, read from its card: SETTINGS/MIDIFollow.XML, which the firmware
// rewrites whenever MIDI Follow settings change (src/deluge/io/midi/midi_follow.cpp `writeDefaultsToFile`). It is fetched with
// the stock JSON file sysex (storage/smsysex.cpp: `open` → `read` blocks → `close`), so the app shows the machine's real
// channels instead of assuming its own.

enum DelugeFollowFile {
    static let path = "/SETTINGS/MIDIFollow.XML"
    /// The firmware's blockBufferMax.
    static let blockSize = 1024
    static let replyTimeout: TimeInterval = 2
}

/// The parts of MIDIFollow.XML the SYNTH page depends on.
struct DelugeFollowConfig: Equatable {
    /// Channel 1–16 per channel type (`a`, `b`, `c`, `track_1` … `track_16`); absent = not set (the file says 256).
    var channels: [String: Int] = [:]
    /// `none`, `a`, `b`, `c`, `track`, `track_a`, `track_b` or `track_c`.
    var feedback = "none"
    /// CC number per parameter name, as written in `<cc_mappings>`.
    var ccByParam: [String: Int] = [:]

    var channelA: Int? { channels["a"] }
    /// Whether CCs come back on channel A (knob values the Deluge confirms).
    var feedsBackOnA: Bool { feedback == "a" || feedback == "track_a" }
    var feedsBackOnTracks: Bool { feedback.hasPrefix("track") }
    /// Track number (1–16) per channel, for telling which track the Deluge has selected from track feedback.
    var trackByChannel: [Int: Int] {
        var result: [Int: Int] = [:]
        for track in 1...16 { if let channel = channels["track_\(track)"] { result[channel] = track } }
        return result
    }
}

/// Parses MIDIFollow.XML; tag names are matched without case so older files (upper-case tags) read too.
func parseDelugeFollowXML(_ data: Data) -> DelugeFollowConfig? {
    final class Reader: NSObject, XMLParserDelegate {
        var config = DelugeFollowConfig()
        var path: [String] = []
        var text = ""
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            path.append(name.lowercased()); text = ""
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = path.last ?? ""
            if path.contains("cc_mappings"), tag != "cc_mappings", let cc = Int(value), (0...127).contains(cc) {
                config.ccByParam[name] = cc
            } else if path.contains("channels"), tag == "channel", path.count >= 2, let channel = Int(value) {
                if (1...16).contains(channel) { config.channels[path[path.count - 2]] = channel }
            } else if path.contains("feedback"), tag == "channel" {
                config.feedback = value.lowercased()
            }
            path.removeLast(); text = ""
        }
    }
    let parser = XMLParser(data: data), reader = Reader()
    parser.delegate = reader
    return parser.parse() ? reader.config : nil
}

/// `F0 00 21 7B 01 04 <seq> <json> F7`: one stock JSON request.
func delugeJSONRequest(_ json: String, seq: UInt8) -> [UInt8] {
    [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x04, seq & 0x7F] + Array(json.utf8) + [0xF7]
}

/// A JSON reply (`F0 00 21 7B 01 05 <seq> {…} [00 <7-bit data>] F7`): its sequence byte, body under `key` and binary tail.
func parseDelugeJSONReply(_ message: [UInt8], key: String) -> (seq: UInt8, body: [String: Any], tail: [UInt8])? {
    let header: [UInt8] = [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05]
    guard message.count > 9, Array(message.prefix(6)) == header, message.last == 0xF7 else { return nil }
    let payload = Array(message[7..<(message.count - 1)])
    let split = payload.firstIndex(of: 0) ?? payload.count
    guard let root = (try? JSONSerialization.jsonObject(with: Data(payload[..<split]))) as? [String: Any],
          let body = root[key] as? [String: Any] else { return nil }
    return (message[6], body, split < payload.count ? Array(payload[(split + 1)...]) : [])
}

/// Undoes the `read` reply's packing: each group = one byte of high bits, then up to 7 low-7-bit bytes.
func unpackDelugeFileBlock(_ packed: [UInt8]) -> [UInt8] {
    var output: [UInt8] = []
    var index = 0
    while index < packed.count {
        let high = packed[index]
        let count = min(7, packed.count - index - 1)
        for bit in 0..<max(0, count) { output.append(packed[index + 1 + bit] | (high & (1 << bit) != 0 ? 0x80 : 0)) }
        index += 8
    }
    return output
}

/// Reads MIDIFollow.XML from the card: open, read block by block, close.
final class DelugeFollowConfigReader {
    enum State: Equatable {
        case idle, reading
        case loaded(DelugeFollowConfig, Date)
        case failed(String)
    }
    var changed: (() -> Void)?
    private(set) var state = State.idle { didSet { changed?() } }
    var config: DelugeFollowConfig? { if case .loaded(let config, _) = state { return config }; return nil }
    /// The file as last read, byte for byte; the Follow setup edits this, never a rebuilt file.
    private(set) var raw: [UInt8] = []
    private let send: ([UInt8]) -> Bool
    private var seq: UInt8 = 0
    private var fileID = 0, size = 0
    private var data: [UInt8] = []
    private var timeout: Timer?

    /// - Parameter send: delivers one sysex message to the Deluge; false when it is not connected.
    init(send: @escaping ([UInt8]) -> Bool) { self.send = send }

    func reload() {
        guard state != .reading else { return }
        data = []; fileID = 0
        state = .reading
        request("{\"open\":{\"path\":\"\(DelugeFollowFile.path)\"}}")
    }

    /// Takes any sysex from the Deluge; only replies to this reader's last request are used.
    func receive(_ message: [UInt8]) {
        guard state == .reading else { return }
        if let reply = parseDelugeJSONReply(message, key: "^open"), reply.seq == seq {
            guard (reply.body["err"] as? Int ?? 1) == 0, let fid = reply.body["fid"] as? Int, fid != 0 else {
                return fail("The card has no \(DelugeFollowFile.path) (MIDI Follow never configured).")
            }
            fileID = fid; size = reply.body["size"] as? Int ?? 0
            readNext()
        } else if let reply = parseDelugeJSONReply(message, key: "^read"), reply.seq == seq {
            guard (reply.body["err"] as? Int ?? 1) == 0 else { return fail("Reading \(DelugeFollowFile.path) failed.") }
            let block = unpackDelugeFileBlock(reply.tail)
            data += block.prefix(reply.body["size"] as? Int ?? block.count)
            if data.count < size, !block.isEmpty { readNext() } else { finish() }
        }
    }

    private func readNext() {
        request("{\"read\":{\"fid\":\(fileID),\"addr\":\(data.count),\"size\":\(DelugeFollowFile.blockSize)}}")
    }
    private func finish() {
        timeout?.invalidate()
        closeFile()
        guard let config = parseDelugeFollowXML(Data(data)) else { return state = .failed("\(DelugeFollowFile.path) is not readable XML.") }
        raw = data
        state = .loaded(config, Date())
    }
    private func fail(_ reason: String) {
        timeout?.invalidate()
        closeFile()
        state = .failed(reason)
    }
    private func closeFile() {
        guard fileID != 0 else { return }
        seq = seq % 7 + 1
        _ = send(delugeJSONRequest("{\"close\":{\"fid\":\(fileID)}}", seq: seq))
        fileID = 0
    }
    private func request(_ json: String) {
        // Ids 1–7 are shared with the song report and the card listing; replies are also told apart by their key.
        seq = seq % 7 + 1
        guard send(delugeJSONRequest(json, seq: seq)) else { return fail("Deluge MIDI not found.") }
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: DelugeFollowFile.replyTimeout, repeats: false) { [weak self] _ in
            self?.fail("The Deluge did not answer the card request.")
        }
    }
}

/// A `^read` reply as the firmware packs it, for the self-test.
func delugeReadReply(seq: UInt8, fid: Int, addr: Int, bytes: [UInt8]) -> [UInt8] {
    var packed: [UInt8] = []
    for start in stride(from: 0, to: bytes.count, by: 7) {
        let group = Array(bytes[start..<min(start + 7, bytes.count)])
        var high: UInt8 = 0
        for (bit, byte) in group.enumerated() where byte & 0x80 != 0 { high |= 1 << bit }
        packed += [high] + group.map { $0 & 0x7F }
    }
    let json = "{\"^read\":{\"fid\":\(fid),\"addr\":\(addr),\"size\":\(bytes.count),\"err\":0}}"
    return [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, seq] + Array(json.utf8) + [0] + packed + [0xF7]
}

/// XML parsing, block unpacking and the open/read/close sequence; returns one PASS line.
func delugeFollowConfigSelfTest() -> String {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <defaults><cc_mappings><volume>7</volume><lpfFrequency>74</lpfFrequency></cc_mappings>
    <settings><channels><a><channel>15</channel></a><b><channel>256</channel></b><track_3><channel>3</channel></track_3></channels>
    <kit_root_note><note>36</note></kit_root_note><feedback><channel>track_a</channel><automation>disabled</automation><filter>1</filter></feedback>
    </settings></defaults>
    """
    guard let config = parseDelugeFollowXML(Data(xml.utf8)) else { preconditionFailure("XML parses") }
    precondition(config.channelA == 15 && config.channels["b"] == nil && config.trackByChannel == [3: 3], "channels, 256 = not set")
    precondition(config.feedsBackOnA && config.feedsBackOnTracks && config.ccByParam == ["volume": 7, "lpfFrequency": 74], "feedback + cc map")
    let bytes: [UInt8] = Array("é<a>".utf8) + [0xFF, 0x00, 0x80]
    let reply = delugeReadReply(seq: 2, fid: 5, addr: 0, bytes: bytes)
    precondition(unpackDelugeFileBlock(parseDelugeJSONReply(reply, key: "^read")!.tail) == bytes, "7-bit block unpacks, high bits restored")

    var sent: [[UInt8]] = []
    let reader = DelugeFollowConfigReader { sent.append($0); return true }
    reader.reload()
    precondition(String(decoding: sent[0], as: UTF8.self).contains("\"open\""), "starts with open")
    let open = "{\"^open\":{\"fid\":9,\"size\":\(xml.utf8.count),\"err\":0}}"
    reader.receive([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, sent[0][6]] + Array(open.utf8) + [0xF7])
    precondition(String(decoding: sent[1], as: UTF8.self).contains("\"read\":{\"fid\":9,\"addr\":0"), "then reads from 0")
    reader.receive(delugeReadReply(seq: sent[1][6], fid: 9, addr: 0, bytes: Array(xml.utf8)))
    precondition(reader.config == config && String(decoding: sent[2], as: UTF8.self).contains("\"close\""), "loads, then closes the file")
    return "PASS: Deluge MIDIFollow.XML: open/read/close over JSON sysex, 7-bit blocks, channels / feedback / CC map parsed"
}
