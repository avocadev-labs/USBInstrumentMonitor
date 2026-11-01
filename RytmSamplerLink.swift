import Foundation
import CoreMIDI

/// Where a shown value comes from.
enum RytmValueSource: Equatable {
    /// Read back from the Rytm's kit work buffer (or reported by its own knob over CC / NRPN).
    case confirmed
    /// Sent from the Mac, not yet seen in a read-back.
    case sent
    /// Sent, but the read-back still held another value after `RytmSamplerLink.confirmTimeout`.
    case rejected
    /// Never read from this Rytm.
    case unknown
}

/// Track sound editing over MIDI: CC / NRPN to the track's channel, the kit work-buffer dump (SysEx 0x58) as the source of truth.
/// Has its own CoreMIDI client, so it never disturbs the mute / level traffic of `RytmMixerLink`; the track MIDI channels come
/// from that link's global read-back. Nothing here ever sends a kit, sound or settings dump.
final class RytmSamplerLink {
    /// Read-back older than this after a send marks the value `rejected` (the Rytm needs ~0.3 s to show a CC in its dump).
    static let confirmTimeout: TimeInterval = 1.6
    /// Incoming CCs for a parameter the Mac sent within this window are treated as echoes and ignored.
    static let echoWindow: TimeInterval = 0.3

    let mixer: RytmMixerLink
    var changed: (() -> Void)?
    var statusChanged: ((String) -> Void)?
    /// Decoded 162-byte sounds of the 12 tracks from the last kit read-back; nil = not read yet.
    private(set) var sounds: [[UInt8]?] = Array(repeating: nil, count: 12)
    /// The whole decoded kit from the last read-back (FX track values live at 0x7CA…); nil = not read yet.
    private(set) var kit: [UInt8]?
    private(set) var kitName = ""
    private(set) var lastKitRead: TimeInterval = 0
    /// The decoded pattern work buffer (TRIG defaults, EUCLID, p-lock lanes); nil = not read yet.
    private(set) var pattern: [UInt8]?
    private(set) var lastPatternRead: TimeInterval = 0
    /// The TRIG page is open: the pattern work buffer is polled with the kit.
    var wantsPattern = false
    private(set) var slots: [RytmSampleSlot] = []
    /// Sampler THR (@0x1D) and RLEN (@0x820) from the settings read-back; nil = not read yet.
    private(set) var threshold: Int?, recordLength: Int?
    private(set) var messagesSent = 0
    private var client = MIDIClientRef(), input = MIDIPortRef(), output = MIDIPortRef()
    private var source = MIDIEndpointRef(), destination = MIDIEndpointRef()
    private var assembler = SysExAssembler()
    private var controls = MIDIControlParser()
    private let lock = NSLock()
    /// Latest values waiting for the next send tick, and the last value sent, per track and parameter key.
    private var outbox: [Int: [String: (RytmParam, Int)]] = [:]
    private var pending: [Int: [String: (value: Int, at: TimeInterval)]] = [:]
    private var rejectedKeys: [Int: Set<String>] = [:]
    /// Values reported by the Rytm's own knobs since the last dump (CC scale), per track and CC.
    private var live: [Int: [UInt8: Int]] = [:]
    /// When the Mac last sent each CC, per track (echo guard).
    private var sentAt: [Int: [UInt8: TimeInterval]] = [:]
    private var nrpnSelect: [UInt8: (msb: UInt8, lsb: UInt8, data: UInt8?)] = [:]
    private var pollTimer: Timer?, sendTimer: Timer?
    private var settingsDue: TimeInterval = 0
    private(set) var active = false

    init(mixer: RytmMixerLink) {
        self.mixer = mixer
        MIDIClientCreate("Rytm Sampler" as CFString, nil, nil, &client)
        MIDIOutputPortCreate(client, "Sampler edits" as CFString, &output)
        MIDIInputPortCreateWithBlock(client, "Sampler read-back" as CFString, &input) { [weak self] list, _ in self?.receive(list) }
    }
    deinit {
        pollTimer?.invalidate(); sendTimer?.invalidate()
        if source != 0 { MIDIPortDisconnectSource(input, source) }
        MIDIPortDispose(input); MIDIPortDispose(output); MIDIClientDispose(client)
    }

    // MARK: Connection and polling

    var connected: Bool { destination != 0 && source != 0 }
    /// Reads the kit every second and the settings every 3 s while the SAMPLER view is open; idle otherwise.
    func setActive(_ on: Bool) {
        active = on
        pollTimer?.invalidate(); pollTimer = nil
        guard on else { return }
        poll()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common); pollTimer = timer
    }
    private func connect() {
        let named = { (endpoint: MIDIEndpointRef) in self.mixer.endpointName(endpoint).contains("rytm") }
        let next = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first(where: named) ?? 0
        destination = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first(where: named) ?? 0
        guard next != source else { return }
        if source != 0 { MIDIPortDisconnectSource(input, source) }
        source = next
        if source != 0 { MIDIPortConnectSource(input, source, nil) } else { sounds = Array(repeating: nil, count: 12); kit = nil; pattern = nil; slots = []; changed?() }
    }
    private func poll() {
        connect()
        guard connected else { return }
        requestKit()
        if wantsPattern { requestPattern() }
        let now = Date.timeIntervalSinceReferenceDate
        if now >= settingsDue { settingsDue = now + 3; requestSettings() }
    }
    func requestKit() { var bytes = [UInt8](repeating: 0, count: 15); ar_kit_request_x(&bytes, 0, 0); _ = sendRaw(bytes) }
    func requestPattern() { _ = sendRaw(rytmPatternRequest()) }
    func requestSettings() { var bytes = [UInt8](repeating: 0, count: 15); ar_settings_request(&bytes, 0); _ = sendRaw(bytes) }
    private func sendRaw(_ bytes: [UInt8]) -> Bool { destination != 0 && sendMIDIBytes(bytes, port: output, to: destination) }

    // MARK: Values

    /// The track's MIDI channel (0–15) from the global read-back, or nil when it is OFF or not read yet.
    func channel(track: Int) -> UInt8? {
        guard mixer.globalReady, mixer.channels.indices.contains(track), mixer.channels[track] < 16 else { return nil }
        return mixer.channels[track]
    }
    /// Why the track cannot be edited right now, or nil when it can.
    func blocker(track: Int) -> String? {
        guard connected else { return "Rytm MIDI is disconnected." }
        guard mixer.globalReady else { return "Waiting for the Rytm's MIDI settings." }
        guard mixer.ccReceive else { return "Turn on GLOBAL > MIDI CONFIG > PORT CONFIG > PARAM RECEIVE (CC/NRPN) on the Rytm." }
        guard channel(track: track) != nil else { return "\(rytmPadName(track)) has no MIDI channel (GLOBAL > MIDI CONFIG > CHANNELS)." }
        return nil
    }
    func machine(track: Int) -> RytmMachine? { sounds[safe: track]?.flatMap { rytmMachines[Int($0[RytmSoundOffset.machine])] } }
    /// The bytes a parameter is read from: the track's 162-byte sound (the whole kit for the FX track), the kit, the
    /// track's pattern block or the whole pattern.
    private func bytes(track: Int, scope: RytmParamScope = .sound) -> [UInt8]? {
        switch scope {
        case .sound: return track == rytmFXTrack ? kit : sounds[safe: track] ?? nil
        case .kit: return kit
        case .patternTrack: return pattern.flatMap { rytmPatternTrack(pattern: $0, track: track) }
        case .pattern: return pattern
        }
    }
    /// Every parameter with a fixed CC on a track (SRC slots of its current machine and the TRIG pages included).
    private func params(track: Int) -> [RytmParam] {
        guard track != rytmFXTrack else { return rytmFXParams }
        let trigs = rytmTrigPages(track: track).flatMap(\.params).compactMap { $0 }
        return allTrackParams + trigs + (machine(track: track)?.slots.compactMap { $0 } ?? [])
    }
    /// Pending-edit key; the four trig flags share one word, so the mask is part of it.
    private func key(_ param: RytmParam) -> String { "\(param.scope)@\(param.offset)/\(param.mask ?? 0)" }
    /// Shown value and its source: a pending Mac edit wins, then a knob move on the Rytm, then the last read-back.
    func value(_ param: RytmParam, track: Int) -> (value: Int?, source: RytmValueSource) {
        if let sent = pending[track]?[key(param)] { return (sent.value, .sent) }
        if param.hasMIDI, let reported = live[track]?[param.cc], param.format != .lfoDestination {
            return (param.fine ? reported << 7 : reported, .confirmed)
        }
        guard let sound = bytes(track: track, scope: param.scope) else { return (nil, .unknown) }
        return (param.value(in: sound), rejectedKeys[track]?.contains(key(param)) == true ? .rejected : .confirmed)
    }
    /// Queues a new value for the next send tick (every 20 ms the latest value per parameter goes out, never a backlog).
    /// - Returns: nil when queued, or why it was not.
    @discardableResult func set(_ param: RytmParam, track: Int, value: Int) -> String? {
        if let problem = blocker(track: track) { return problem }
        guard param.verified else { return "\(param.label): CC order not confirmed for this machine; nothing sent." }
        let clamped = min(max(value, param.range.lowerBound), param.range.upperBound)
        outbox[track, default: [:]][key(param)] = (param, clamped)
        pending[track, default: [:]][key(param)] = (clamped, Date.timeIntervalSinceReferenceDate)
        rejectedKeys[track]?.remove(key(param))
        live[track]?[param.cc] = nil
        if sendTimer == nil {
            let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.flush() }
            RunLoop.main.add(timer, forMode: .common); sendTimer = timer
        }
        changed?()
        return nil
    }
    private func flush() {
        guard !outbox.isEmpty else { sendTimer?.invalidate(); sendTimer = nil; confirmSoon(); return }
        for (track, edits) in outbox {
            guard let channel = channel(track: track) else { continue }
            for (param, value) in edits.values where sendRaw(param.messages(value: value, channel: channel)) {
                messagesSent += 1; sentAt[track, default: [:]][param.cc] = Date.timeIntervalSinceReferenceDate
            }
        }
        outbox.removeAll()
    }
    private var confirmScheduled = false
    /// One read-back 0.45 s after the last send (the Rytm takes ~0.3 s to show a CC in its dump).
    private func confirmSoon() {
        guard !confirmScheduled else { return }
        confirmScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self else { return }
            self.confirmScheduled = false; self.requestKit()
            if self.wantsPattern { self.requestPattern() }
        }
    }
    /// Switches the track's machine (CC 15 = machine id). The Rytm rewrites the SRC values; the caller confirms first.
    func setMachine(_ id: Int, track: Int) -> String? {
        if let problem = blocker(track: track) { return problem }
        guard rytmAllowedMachines(track: track).contains(id), let channel = channel(track: track) else { return "That machine is not available on \(rytmPadName(track))." }
        guard sendRaw([0xB0 | channel, 15, UInt8(id)]) else { return "MIDI send failed." }
        messagesSent += 1; confirmSoon()
        return nil
    }
    /// Plays the track like its pad (note C4 on its channel, through the shared link).
    func audition(track: Int) -> String? { mixer.playPad(track) }
    /// Why PLAY ON RYTM cannot play the track (MIDI and its channel only; works with the sequencer stopped), or nil.
    func auditionBlocker(track: Int) -> String? { mixer.padBlocker(track) }

    // MARK: Read-back

    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        lock.lock(); defer { lock.unlock() }
        consumeMIDIPackets(list) { byte, _ in
            if let control = controls.receive(byte) { DispatchQueue.main.async { [weak self] in self?.control(control.channel, control.controller, control.value) } }
            if let message = assembler.receive(byte) { DispatchQueue.main.async { [weak self] in self?.decode(message) } }
        }
    }
    /// A CC or NRPN from the Rytm's own knobs (PARAM OUTPUT = CC or NRPN): shown at once, until the next dump.
    private func control(_ channel: UInt8, _ cc: UInt8, _ value: UInt8) {
        let tracks = (0...rytmFXTrack).filter { mixer.channels.indices.contains($0) && mixer.channels[$0] == channel }
        var number = cc, data = Int(value)
        switch cc {
        case 99: nrpnSelect[channel] = (value, nrpnSelect[channel]?.lsb ?? 0, nil); return
        case 98: nrpnSelect[channel] = (nrpnSelect[channel]?.msb ?? 0, value, nil); return
        case 6:
            guard let select = nrpnSelect[channel], let track = tracks.first,
                  let param = params(track: track).first(where: { $0.nrpnMSB == select.msb && $0.nrpn == select.lsb }) else { return }
            number = param.cc; data = Int(value)
        case 38: return
        default: break
        }
        let now = Date.timeIntervalSinceReferenceDate
        for track in tracks {
            if let sent = sentAt[track]?[number], now - sent < Self.echoWindow { continue }
            live[track, default: [:]][number] = data
        }
        changed?()
    }
    /// Every parameter with a fixed CC (the SRC page is per machine and resolved through `machine(track:)`).
    private var allTrackParams: [RytmParam] { rytmSampleParams + rytmFilterParams + rytmAmpParams + rytmLFOParams }
    private func decode(_ data: [UInt8]) {
        guard data.count > 14, Array(data.prefix(5)) == [0xF0, 0, 0x20, 0x3C, 7] else { return }
        var raw = [UInt8](repeating: 0, count: 32768), length = UInt32(0), meta = ar_sysex_meta_t()
        switch data[6] {
        case 0x52, 0x58:
            guard ar_kit_syx_to_raw(&raw, data, UInt32(data.count), &length, &meta).rawValue == 0 else { return }
            let kit = Array(raw.prefix(Int(length)))
            self.kit = kit
            sounds = (0..<12).map { rytmTrackSound(kit: kit, track: $0) }
            kitName = String(bytes: kit[4..<min(19, kit.count)].prefix { $0 != 0 }, encoding: .ascii) ?? ""
            lastKitRead = Date.timeIntervalSinceReferenceDate
            settle()
        case 0x54, 0x5A:
            guard let pattern = rytmDecodePattern(data), pattern.count >= RytmPatternLayout.size else { return }
            self.pattern = pattern
            lastPatternRead = Date.timeIntervalSinceReferenceDate
            settle()
        case 0x56, 0x5C:
            guard ar_settings_syx_to_raw(&raw, data, UInt32(data.count), &length, &meta).rawValue == 0, length > 0x820 else { return }
            let settings = Array(raw.prefix(Int(length)))
            slots = rytmSampleSlots(settings: settings)
            threshold = Int(settings[0x1D]); recordLength = Int(settings[0x820])
        default: return
        }
        changed?()
    }
    /// Pending edits the dump now shows become confirmed; ones still different after the timeout become rejected.
    private func settle() {
        let now = Date.timeIntervalSinceReferenceDate
        live.removeAll()
        for (track, edits) in pending {
            for (offset, edit) in edits {
                guard let param = params(track: track).first(where: { key($0) == offset }) else {
                    pending[track]?[offset] = nil; continue
                }
                // Judge an edit only by a read-back of its own dump taken after it was sent.
                let readAt = [.patternTrack, .pattern].contains(param.scope) ? lastPatternRead : lastKitRead
                guard readAt > edit.at, let sound = bytes(track: track, scope: param.scope) else { continue }
                if param.value(in: sound) == edit.value { pending[track]?[offset] = nil }
                else if now - edit.at > Self.confirmTimeout {
                    pending[track]?[offset] = nil; rejectedKeys[track, default: []].insert(offset)
                    statusChanged?("\(rytmPadName(track)) \(param.label): the Rytm kept \(param.display(param.value(in: sound))).")
                }
            }
        }
    }
    /// One byte of a track's sound from the last read-back (menu-only SOUND SETTINGS have no CC), or nil.
    func soundByte(track: Int, offset: Int) -> UInt8? { sounds[safe: track]??[safe: offset] }
    /// Slot used by a track's sound right now (0 = OFF).
    func sampleSlot(track: Int) -> Int? { sounds[safe: track]?.map { Int($0[0x30]) } }
    /// Identity bytes of the sample the track plays (matches `RytmSampleSlot.identity`).
    func sampleIdentity(track: Int) -> String? { sounds[safe: track]?.map { rytmHex(Array($0[RytmSoundOffset.sampleIdentity..<RytmSoundOffset.sampleIdentity + 16])) } }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
