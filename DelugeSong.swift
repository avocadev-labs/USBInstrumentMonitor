import Foundation
import CoreMIDI

// The loaded Deluge song's tracks and their USB routing, read from the firmware's `song` JSON sysex request
// (DelugeFirmware branch usb-song-report, docs/USB_AUDIO.md). Names and routing come only from the Deluge:
// a USB channel never stands for a track by itself.

/// One routable track (MIDI and CV tracks are left out by the firmware) in song order.
struct DelugeTrack: Equatable {
    let index: Int
    let name: String
    let type: String
    /// Raw UsbRoute bits as saved in the song: bit 0 main outputs, bits 1–8 mono channel 1–8, bits 9–12 stereo pair 1-2…7-8.
    let usb: Int
}

struct DelugeSong: Equatable {
    var name = ""
    var dir = ""
    var rev = 0
    /// Channels 1–2 carry the main mix; track destinations there are silent.
    var mainMix = false
    var count = 0
    var tracks: [DelugeTrack] = []
}

/// One USB destination of a track: a stereo pair (channel = its left channel) or a single mono channel, zero-based.
struct DelugeRoute: Equatable {
    let channel: Int
    let stereo: Bool
}

/// The destinations a track is actually heard on, mono channels first, in channel order.
/// - Parameters:
///   - usb: the track's UsbRoute bits.
///   - mainMix: whether channels 1–2 are held by the main mix, which silences destinations there.
/// - Returns: the audible routes; empty when the track is not on USB.
func delugeRoutes(usb: Int, mainMix: Bool) -> [DelugeRoute] {
    let mono = (0..<8).filter { usb & (1 << ($0 + 1)) != 0 && !(mainMix && $0 < 2) }.map { DelugeRoute(channel: $0, stereo: false) }
    let pairs = (0..<4).filter { usb & (1 << ($0 + 9)) != 0 && !(mainMix && $0 == 0) }.map { DelugeRoute(channel: $0 * 2, stereo: true) }
    return (mono + pairs).sorted { $0.channel < $1.channel }
}

/// `F0 00 21 7B 01 04 <seq> {"song":{…}} F7`: asks for `lines` tracks from `offset`.
func delugeSongRequest(offset: Int, lines: Int = 8, seq: UInt8) -> [UInt8] {
    let json = "{\"song\":{\"offset\":\(offset),\"lines\":\(lines)}}"
    return [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x04, seq & 0x7F] + Array(json.utf8) + [0xF7]
}

/// Parses a `^song` reply (`F0 00 21 7B 01 05 <seq> {json} F7`); nil for any other message.
/// - Returns: the song header plus the tracks of this page in `tracks`.
func parseDelugeSongReply(_ message: [UInt8]) -> DelugeSong? {
    let header: [UInt8] = [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x05]
    guard message.count > 9, Array(message.prefix(6)) == header, message.last == 0xF7 else { return nil }
    let json = Data(message[7..<(message.count - 1)])
    guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
          let body = root["^song"] as? [String: Any] else { return nil }
    let tracks = (body["tracks"] as? [[String: Any]] ?? []).compactMap { item -> DelugeTrack? in
        guard let index = item["index"] as? Int, let usb = item["usb"] as? Int else { return nil }
        return DelugeTrack(index: index, name: item["name"] as? String ?? "", type: item["type"] as? String ?? "", usb: usb)
    }
    return DelugeSong(name: body["name"] as? String ?? "", dir: body["dir"] as? String ?? "", rev: body["rev"] as? Int ?? 0,
                      mainMix: (body["mainMix"] as? Int ?? 0) != 0, count: body["count"] as? Int ?? 0, tracks: tracks)
}

/// Collects one complete sysex message (F0 … F7) at a time from a MIDI byte stream; real-time bytes pass through it.
struct SysExAssembler {
    private var buffer: [UInt8] = []
    let limit: Int
    init(limit: Int = 40000) { self.limit = limit }
    /// - Returns: the finished message when `byte` is its F7.
    mutating func receive(_ byte: UInt8) -> [UInt8]? {
        if byte >= 0xF8 { return nil }
        if byte == 0xF0 { buffer = [byte]; return nil }
        guard !buffer.isEmpty else { return nil }
        buffer.append(byte)
        if byte == 0xF7 { defer { buffer.removeAll() }; return buffer }
        if buffer.count > limit { buffer.removeAll() }
        return nil
    }
}

/// Sends raw MIDI bytes (one message or a whole sysex) to one destination.
@discardableResult func sendMIDIBytes(_ bytes: [UInt8], port: MIDIPortRef, to destination: MIDIEndpointRef) -> Bool {
    // Inside a plug-in the host's MIDI out mirrors channel-voice messages, and carries them alone while the USB port is absent.
    let mirrored = MonitorHost.midiOut.map { tap -> Bool in
        guard let status = bytes.first, status < 0xF0 else { return false }
        tap(bytes); return true
    } ?? false
    guard destination != 0, !bytes.isEmpty else { return mirrored }
    let size = bytes.count + 1024
    let allocation = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
    defer { allocation.deallocate() }
    let list = allocation.bindMemory(to: MIDIPacketList.self, capacity: 1)
    let first = MIDIPacketListInit(list)
    return bytes.withUnsafeBufferPointer { data in
        MIDIPacketListAdd(list, size, first, 0, bytes.count, data.baseAddress!)
        return MIDISend(port, destination, list) == noErr
    }
}

/// Polls the Deluge once a second for its song report and publishes the whole track list whenever `rev` changes,
/// which covers loading another song, renaming, and every routing edit made on the machine.
final class DelugeSongLink {
    enum State: Equatable {
        case disconnected
        case waiting
        /// The Deluge answers MIDI but not the `song` request: firmware without the usb-song-report addition.
        case unsupported
        case ready(DelugeSong)
    }
    var changed: ((State) -> Void)?
    private(set) var state: State = .disconnected { didSet { if state != oldValue { changed?(state) } } }
    private static let pollInterval: TimeInterval = 1
    /// Unanswered polls before the firmware is taken not to support the request.
    private static let unansweredLimit = 4
    private var client = MIDIClientRef(), input = MIDIPortRef(), output = MIDIPortRef()
    private var sources: [MIDIEndpointRef] = []
    private var destination = MIDIEndpointRef()
    private var assembler = SysExAssembler()
    private let lock = NSLock()
    private var timer: Timer?
    private var seq: UInt8 = 0
    private var unanswered = 0
    /// Pages of a newer `rev` still being collected; published only once complete.
    private var pending: DelugeSong?

    init() {
        MIDIClientCreateWithBlock("Deluge Song" as CFString, &client) { [weak self] _ in
            DispatchQueue.main.async { self?.connect() }
        }
        MIDIOutputPortCreate(client, "Song requests" as CFString, &output)
        MIDIInputPortCreateWithBlock(client, "Song reports" as CFString, &input) { [weak self] list, _ in self?.receive(list) }
    }
    deinit {
        timer?.invalidate()
        sources.forEach { MIDIPortDisconnectSource(input, $0) }
        MIDIPortDispose(input); MIDIPortDispose(output); MIDIClientDispose(client)
    }
    func start() {
        connect()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
        poll()
    }
    /// Listens on every Deluge port (it answers on the one asked) and asks on the first.
    private func connect() {
        let found = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter(isDelugeEndpoint)
        destination = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first(where: isDelugeEndpoint) ?? 0
        if found != sources {
            sources.forEach { MIDIPortDisconnectSource(input, $0) }
            sources = found
            sources.forEach { MIDIPortConnectSource(input, $0, nil) }
        }
        if destination == 0 { pending = nil; unanswered = 0; state = .disconnected }
        else if state == .disconnected { state = .waiting }
    }
    private func poll() {
        guard destination != 0 else { return connect() }
        if pending == nil {
            unanswered += 1
            if unanswered > Self.unansweredLimit, case .waiting = state { state = .unsupported }
        }
        request(offset: pending?.tracks.count ?? 0)
    }
    private func request(offset: Int) {
        seq = seq % 7 + 1 // message ids 1–7 of session 0; the firmware hands sessions 1–15 to other clients.
        sendMIDIBytes(delugeSongRequest(offset: offset, seq: seq), port: output, to: destination)
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        lock.lock(); defer { lock.unlock() }
        consumeMIDIPackets(list) { byte, _ in
            guard let message = assembler.receive(byte), let page = parseDelugeSongReply(message) else { return }
            DispatchQueue.main.async { [weak self] in self?.accept(page) }
        }
    }
    /// Page 0 with an unchanged `rev` confirms the current list; a new `rev` starts collecting, later pages extend it.
    private func accept(_ page: DelugeSong) {
        unanswered = 0
        if case .ready(let current) = state, current.rev == page.rev, pending == nil { return }
        let firstIndex = page.tracks.first?.index ?? page.count
        if firstIndex == 0, pending?.rev != page.rev {
            pending = page
        } else if let collecting = pending, collecting.rev == page.rev, firstIndex == collecting.tracks.count {
            pending?.tracks += page.tracks
        } else if let collecting = pending, collecting.rev != page.rev {
            // The song changed between pages: start over so the list never mixes two revisions.
            pending = nil
            return request(offset: 0)
        } else {
            return // a repeated page
        }
        guard let collected = pending else { return }
        if collected.tracks.count >= collected.count || page.tracks.isEmpty {
            pending = nil
            state = .ready(collected)
        } else {
            request(offset: collected.tracks.count)
        }
    }
}
