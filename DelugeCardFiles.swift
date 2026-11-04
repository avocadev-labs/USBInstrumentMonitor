import Foundation

// The Deluge's SD card over USB, through the stock JSON file sysex (storage/smsysex.cpp): `dir` pages of 25 entries,
// `open` → `read` / `write` blocks → `close`. One request is in flight at a time; replies are matched on their sequence byte
// (8–15 here, so they never collide with the Follow-settings and song readers, which use 1–7) and on their key.
// Needs the card in the Deluge: with the card in a Mac's reader every request answers err 1 (FR_DISK_ERR).

enum DelugeCardLimits {
    /// Raw bytes per `write` block; packed to 7 bits it stays far below the firmware's 1024-byte block buffer.
    static let writeBlockSize = 512
    static let readBlockSize = 1024
    /// The firmware's MAX_DIR_LINES.
    static let dirPage = 25
    static let replyTimeout: TimeInterval = 3
}

struct DelugeCardError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// One `dir` entry.
struct DelugeCardEntry: Equatable {
    let name: String
    let size: Int
    let isFolder: Bool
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

/// Escapes a card path for a JSON string.
private func jsonPath(_ path: String) -> String {
    path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
}

/// Card access for the pages: queued list / read / write, each answered once through its `done`.
final class DelugeCard {
    private let send: ([UInt8]) -> Bool
    private var queue: [DelugeCardOperation] = []
    private var current: DelugeCardOperation?
    private var seq: UInt8 = 15

    /// - Parameter send: delivers one sysex message to the Deluge; false when it is not connected.
    init(send: @escaping ([UInt8]) -> Bool) { self.send = send }

    /// Every entry of a folder, all pages.
    func list(_ folder: String, done: @escaping (Result<[DelugeCardEntry], DelugeCardError>) -> Void) {
        enqueue(DelugeCardList(folder: folder, done: done))
    }
    /// A whole file.
    func read(_ path: String, done: @escaping (Result<[UInt8], DelugeCardError>) -> Void) {
        enqueue(DelugeCardRead(path: path, done: done))
    }
    /// Creates or replaces a file (missing folders are created by the firmware).
    func write(_ path: String, bytes: [UInt8], done: @escaping (DelugeCardError?) -> Void) {
        enqueue(DelugeCardWrite(path: path, bytes: bytes, done: done))
    }
    /// Takes any sysex from the Deluge.
    func receive(_ message: [UInt8]) {
        guard let current, let reply = parseDelugeJSONReply(message, key: current.awaitedKey), reply.seq == current.seq else { return }
        current.handle(reply.body, tail: reply.tail)
    }

    private func enqueue(_ operation: DelugeCardOperation) {
        queue.append(operation)
        if current == nil { startNext() }
    }
    private func startNext() {
        guard !queue.isEmpty else { current = nil; return }
        let operation = queue.removeFirst()
        current = operation
        operation.request = { [weak self, weak operation] json, key, tail in
            guard let self, let operation else { return }
            self.seq = self.seq == 15 ? 8 : self.seq + 1
            operation.seq = self.seq; operation.awaitedKey = key
            let message = tail.map { Array(delugeJSONRequest(json, seq: self.seq).dropLast()) + [0] + $0 + [0xF7] }
                ?? delugeJSONRequest(json, seq: self.seq)
            guard self.send(message) else { return operation.fail("Deluge MIDI not found.") }
            operation.armTimeout()
        }
        operation.finished = { [weak self] in self?.startNext() }
        operation.start()
    }
}

/// One queued card request; subclasses drive their own open / read / write / close steps.
class DelugeCardOperation {
    var seq: UInt8 = 0
    var awaitedKey = ""
    /// Sends `json` (plus an optional packed binary tail) and waits for the reply under `key`.
    var request: ((_ json: String, _ key: String, _ tail: [UInt8]?) -> Void)?
    var finished: (() -> Void)?
    private var timeout: Timer?
    private var done = false
    /// File id still open on the Deluge, closed on failure.
    var openFileID = 0

    func start() {}
    func handle(_ body: [String: Any], tail: [UInt8]) {}
    func complete() {}
    func reportFailure(_ error: DelugeCardError) {}

    func armTimeout() {
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: DelugeCardLimits.replyTimeout, repeats: false) { [weak self] _ in
            self?.fail("The Deluge did not answer the card request. Is its SD card inserted?")
        }
    }
    func succeed() {
        guard !done else { return }
        done = true; timeout?.invalidate()
        complete(); finished?()
    }
    func fail(_ message: String) {
        guard !done else { return }
        done = true; timeout?.invalidate()
        if openFileID != 0 { request?("{\"close\":{\"fid\":\(openFileID)}}", "^close", nil) }
        reportFailure(DelugeCardError(message)); finished?()
    }
    /// The firmware's FRESULT, 0 = OK; 1 = disk error, i.e. no readable card in the Deluge.
    func errorCode(_ body: [String: Any]) -> Int { body["err"] as? Int ?? 1 }
    func cardMessage(_ code: Int, _ what: String) -> String {
        code == 1 ? "The Deluge can't read its SD card (is it inserted, or mounted on the Mac?)." : "\(what) failed (card error \(code))."
    }
}

private final class DelugeCardList: DelugeCardOperation {
    let folder: String
    let done: (Result<[DelugeCardEntry], DelugeCardError>) -> Void
    private var entries: [DelugeCardEntry] = []
    init(folder: String, done: @escaping (Result<[DelugeCardEntry], DelugeCardError>) -> Void) { self.folder = folder; self.done = done }

    override func start() { page() }
    private func page() {
        request?("{\"dir\":{\"path\":\"\(jsonPath(folder))\",\"offset\":\(entries.count),\"lines\":\(DelugeCardLimits.dirPage)}}", "^dir", nil)
    }
    override func handle(_ body: [String: Any], tail: [UInt8]) {
        guard errorCode(body) == 0 else { return fail(cardMessage(errorCode(body), "Listing \(folder)")) }
        let list = body["list"] as? [[String: Any]] ?? []
        entries += list.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            // FatFs attribute 0x10 = directory.
            return DelugeCardEntry(name: name, size: item["size"] as? Int ?? 0, isFolder: (item["attr"] as? Int ?? 0) & 0x10 != 0)
        }
        if list.count == DelugeCardLimits.dirPage { page() } else { succeed() }
    }
    override func complete() { done(.success(entries)) }
    override func reportFailure(_ error: DelugeCardError) { done(.failure(error)) }
}

private final class DelugeCardRead: DelugeCardOperation {
    let path: String
    let done: (Result<[UInt8], DelugeCardError>) -> Void
    private var size = 0
    private var data: [UInt8] = []
    init(path: String, done: @escaping (Result<[UInt8], DelugeCardError>) -> Void) { self.path = path; self.done = done }

    override func start() { request?("{\"open\":{\"path\":\"\(jsonPath(path))\"}}", "^open", nil) }
    override func handle(_ body: [String: Any], tail: [UInt8]) {
        switch awaitedKey {
        case "^open":
            guard errorCode(body) == 0, let fid = body["fid"] as? Int, fid != 0 else { return fail(cardMessage(errorCode(body), "Opening \(path)")) }
            openFileID = fid; size = body["size"] as? Int ?? 0
            readNext()
        case "^read":
            guard errorCode(body) == 0 else { return fail(cardMessage(errorCode(body), "Reading \(path)")) }
            let block = unpackDelugeFileBlock(tail)
            data += block.prefix(body["size"] as? Int ?? block.count)
            if data.count < size, !block.isEmpty { readNext() } else { close() }
        default: // ^close
            openFileID = 0
            succeed()
        }
    }
    private func readNext() {
        request?("{\"read\":{\"fid\":\(openFileID),\"addr\":\(data.count),\"size\":\(DelugeCardLimits.readBlockSize)}}", "^read", nil)
    }
    private func close() { request?("{\"close\":{\"fid\":\(openFileID)}}", "^close", nil) }
    override func complete() { done(.success(data)) }
    override func reportFailure(_ error: DelugeCardError) { done(.failure(error)) }
}

private final class DelugeCardWrite: DelugeCardOperation {
    let path: String, bytes: [UInt8]
    let done: (DelugeCardError?) -> Void
    private var written = 0
    init(path: String, bytes: [UInt8], done: @escaping (DelugeCardError?) -> Void) { self.path = path; self.bytes = bytes; self.done = done }

    override func start() { request?("{\"open\":{\"path\":\"\(jsonPath(path))\",\"write\":1}}", "^open", nil) }
    override func handle(_ body: [String: Any], tail: [UInt8]) {
        switch awaitedKey {
        case "^open":
            guard errorCode(body) == 0, let fid = body["fid"] as? Int, fid != 0 else {
                return fail(cardMessage(errorCode(body), "Opening \(path) for writing"))
            }
            openFileID = fid
            writeNext()
        case "^write":
            let size = body["size"] as? Int ?? 0
            guard errorCode(body) == 0, size > 0 else { return fail(cardMessage(errorCode(body), "Writing \(path)")) }
            written += size
            writeNext()
        default: // ^close
            openFileID = 0
            errorCode(body) == 0 ? succeed() : fail(cardMessage(errorCode(body), "Closing \(path)"))
        }
    }
    private func writeNext() {
        guard written < bytes.count else { request?("{\"close\":{\"fid\":\(openFileID)}}", "^close", nil); return }
        let block = Array(bytes[written..<min(written + DelugeCardLimits.writeBlockSize, bytes.count)])
        request?("{\"write\":{\"fid\":\(openFileID),\"addr\":\(written),\"size\":\(block.count)}}", "^write", packDelugeFileBlock(block))
    }
    override func complete() { done(nil) }
    override func reportFailure(_ error: DelugeCardError) { done(error) }
}

/// List paging, read, write blocks, the queue and the no-card error; returns one PASS line.
func delugeCardFilesSelfTest() -> String {
    let bytes: [UInt8] = Array("é<a>".utf8) + [0xFF, 0x00, 0x80, 0x7F, 0x01]
    precondition(unpackDelugeFileBlock(packDelugeFileBlock(bytes)) == bytes, "7-bit pack round-trips")
    precondition(delugeWriteRequest(fid: 2, addr: 0, bytes: [0x41], seq: 9).suffix(4) == [0, 0, 0x41, 0xF7], "write tail")

    var sent: [[UInt8]] = []
    let card = DelugeCard { sent.append($0); return true }
    func reply(_ key: String, _ body: String, tail: [UInt8] = []) {
        let json = Array("{\"\(key)\":\(body)}".utf8)
        card.receive([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05, sent.last![6]] + json + (tail.isEmpty ? [] : [0] + packDelugeFileBlock(tail)) + [0xF7])
    }
    func last() -> String { String(decoding: sent.last!, as: UTF8.self) }

    var listed: [DelugeCardEntry] = []
    var readBack: [UInt8] = []
    var writeResult: DelugeCardError?? = .none
    let payload = Array(repeating: UInt8(ascii: "x"), count: DelugeCardLimits.writeBlockSize + 10)
    card.list("/SYNTHS") { listed = (try? $0.get()) ?? [] }
    card.read("/SYNTHS/A.XML") { readBack = (try? $0.get()) ?? [] }
    card.write("/SYNTHS/B.XML", bytes: payload) { writeResult = .some($0) }
    precondition(sent.count == 1 && last().contains("\"dir\"") && (8...15).contains(sent[0][6]), "one request at a time, seq 8–15")
    let page = (0..<25).map { "{\"name\":\"P\($0).XML\",\"size\":10,\"attr\":32}" }.joined(separator: ",")
    reply("^dir", "{\"list\":[\(page)],\"err\":0}")
    precondition(last().contains("\"offset\":25"), "full page → next page")
    reply("^dir", "{\"list\":[{\"name\":\"SUB\",\"size\":0,\"attr\":16}],\"err\":0}")
    precondition(listed.count == 26 && listed.last == DelugeCardEntry(name: "SUB", size: 0, isFolder: true), "pages joined, folders marked")

    precondition(last().contains("\"open\":{\"path\":\"/SYNTHS/A.XML\"}"), "then the queued read")
    reply("^open", "{\"fid\":5,\"size\":3,\"err\":0}")
    reply("^read", "{\"fid\":5,\"addr\":0,\"size\":3,\"err\":0}", tail: [0x3C, 0xE9, 0x3E])
    precondition(last().contains("\"close\":{\"fid\":5}"), "closes after the last block")
    reply("^close", "{\"fid\":5,\"err\":0}")
    precondition(readBack == [0x3C, 0xE9, 0x3E], "read assembles and unpacks")

    precondition(last().contains("\"write\":1"), "then the queued write")
    reply("^open", "{\"fid\":6,\"size\":0,\"err\":0}")
    reply("^write", "{\"fid\":6,\"addr\":0,\"size\":\(DelugeCardLimits.writeBlockSize),\"err\":0}")
    precondition(last().contains("\"addr\":\(DelugeCardLimits.writeBlockSize),\"size\":10"), "second block")
    reply("^write", "{\"fid\":6,\"addr\":512,\"size\":10,\"err\":0}")
    reply("^close", "{\"fid\":6,\"err\":0}")
    precondition(writeResult == .some(nil), "write reports success once closed")

    var noCard: DelugeCardError?
    card.list("/SYNTHS") { if case .failure(let error) = $0 { noCard = error } }
    reply("^dir", "{\"list\":[],\"err\":1}")
    precondition(noCard?.message.contains("SD card") == true, "err 1 = no readable card")
    return "PASS: Deluge card files: dir paging, read / write blocks, one request at a time, no-card error"
}
