import Cocoa
import CoreMIDI

let rytmTrackNames = ["BD 1", "SD 2", "RS 3", "CP 4", "BT 5", "LT 6", "MT 7", "HT 8", "CH 9", "OH 10", "CY 11", "CB 12", "FX"]
let rytmVoiceNames = ["BD", "SD", "RS/CP", "BT", "LT", "MT/HT", "CH/OH", "CY/CB"]

/// Note message that plays a Rytm track like its pad: note 36 (the default pitch; chromatic notes are 12–59) on the track's MIDI channel, velocity 100.
/// - Parameters: channel: the track's MIDI channel (0–15); on: note on, or the matching note off.
func rytmPadNote(channel: UInt8, on: Bool) -> [UInt8] { rytmNote(channel: channel, note: 36, on: on) }
/// Note on (velocity 100 unless given, 1–127) or note off for any note; the only bytes an audition ever sends.
func rytmNote(channel: UInt8, note: UInt8, on: Bool, velocity: UInt8 = 100) -> [UInt8] {
    [(on ? 0x90 : 0x80) | (channel & 0x0F), note & 0x7F, on ? min(max(velocity, 1), 127) : 0]
}

/// Gate for Mac auditions. A pad holds its note like the hardware pad (on at mouse down, off at mouse up); a timed hit is
/// released after `tapLength`. A note off is dropped when a newer hit took the same note, so fast repeats are never cut
/// short by an earlier hit's note off. Only note bytes come out: auditioning never sends Start / Continue or touches the clock.
struct RytmNoteGate {
    static let tapLength: TimeInterval = 0.15
    /// Latest hit number per (channel << 8 | note).
    private var latest: [Int: Int] = [:]
    /// Note held by each pad, with its hit number.
    private var held: [Int: (channel: UInt8, note: UInt8, hit: Int)] = [:]
    private var hits = 0
    /// Note on for a pad held down. - Returns: the bytes to send.
    mutating func press(pad: Int, channel: UInt8, note: UInt8, velocity: UInt8 = 100) -> [UInt8] {
        held[pad] = (channel, note, nextHit(channel: channel, note: note))
        return rytmNote(channel: channel, note: note, on: true, velocity: velocity)
    }
    /// Note off for the pad's held note, or nil when nothing is held or a newer hit owns the note.
    mutating func release(pad: Int) -> [UInt8]? {
        guard let note = held.removeValue(forKey: pad) else { return nil }
        return noteOff(channel: note.channel, note: note.note, hit: note.hit)
    }
    /// A timed hit: the note on now, and the hit number to pass to `noteOff` after `tapLength`.
    mutating func tap(channel: UInt8, note: UInt8, velocity: UInt8 = 100) -> (bytes: [UInt8], hit: Int) {
        (rytmNote(channel: channel, note: note, on: true, velocity: velocity), nextHit(channel: channel, note: note))
    }
    /// The note off for `hit`, or nil when a newer hit took the same note.
    func noteOff(channel: UInt8, note: UInt8, hit: Int) -> [UInt8]? {
        latest[Self.key(channel, note)] == hit ? rytmNote(channel: channel, note: note, on: false) : nil
    }
    private mutating func nextHit(channel: UInt8, note: UInt8) -> Int {
        hits += 1; latest[Self.key(channel, note)] = hits
        return hits
    }
    private static func key(_ channel: UInt8, _ note: UInt8) -> Int { Int(channel & 0x0F) << 8 | Int(note & 0x7F) }
}

/// USB audio channel (2–9) carrying a Rytm track (0–11, BD…CB); the four pairs share one channel each.
func rytmTrackChannel(_ track: Int) -> Int { [2, 3, 4, 4, 5, 6, 7, 7, 8, 8, 9, 9][track] }

/// Channel header text: the legend once the Rytm reports its mutes, or the setting that still blocks instant feedback.
func rytmMuteLegend(globalReady: Bool, settingsReady: Bool, muteDest: UInt8, paramOutput: UInt8) -> String {
    guard settingsReady else { return "Tracks" }
    if globalReady && muteDest == 0 { return "Tracks · Rytm MUTE DEST → INT+EXT for instant mutes" }
    if globalReady && paramOutput == 0 { return "Tracks · Rytm PARAM OUTPUT → CC for instant mutes" }
    return "Tracks · green LED = playing, dark = muted · click the LED row to mute"
}

/// Sampler SRC names in settings order (@0x1C): 0–2 are the audio inputs, the rest internal sources.
let rytmSamplerSources = ["L+R", "L", "R", "BD", "SD", "RS/CP", "BT", "LT", "MT/HT", "CH/OH", "CY/CB", "MAIN", "USB L", "USB R", "USB L+R"]

/// Settings dump offsets (libanalogrytm `ar_settings_t`, FW 1.70+): selected track, sampler source and monitor.
enum RytmSettingsOffset {
    /// The machine's selected (active) track 0–11, and its duplicate @0x07 (both written together).
    static let selectedTrack = 0x06, selectedTrackCopy = 0x07
    static let samplerSource = 0x1C
    static let samplerMonitor = 0x1E
}

extension RytmSettingsOffset {
    static func isTrack(_ offset: Int) -> Bool { offset == selectedTrack || offset == selectedTrackCopy }
}

/// Mac → Rytm track selection: sent and waiting for the read-back, confirmed by it, or not taken.
enum RytmTrackSyncState { case sending, confirmed, failed }

/// libanalogrytm raw → SysEx encoder (`ar_global_raw_to_syx`, `ar_settings_raw_to_syx`).
typealias RytmDumpEncoder = (UnsafeMutablePointer<sU8>?, UnsafePointer<sU8>?, sU32, UnsafeMutablePointer<sU32>?, UnsafePointer<ar_sysex_meta_t>?) -> ar_error_t

/// Encodes a decoded Rytm dump back to SysEx with the meta it arrived with.
/// - Parameters: raw: decoded bytes; meta: the dump's own meta; encoder: the object type's encoder.
/// - Returns: the SysEx message, or nil when the encoder fails.
func encodeRytmDump(_ raw: [UInt8], meta: ar_sysex_meta_t, with encoder: RytmDumpEncoder) -> [UInt8]? {
    var metadata = meta, encoded = [UInt8](repeating: 0, count: 4096), size = UInt32(0)
    guard encoder(&encoded, raw, UInt32(raw.count), &size, &metadata).rawValue == 0 else { return nil }
    return Array(encoded.prefix(Int(size)))
}

/// Splits a raw MIDI byte stream into two-byte channel events of one kind (control change by default, or note on),
/// honouring running status and skipping SysEx and real-time bytes.
struct MIDIControlParser {
    /// Status nibble to report: 0xB0 control change, 0x90 note on (then `controller` = note, `value` = velocity).
    let kind: UInt8
    init(kind: UInt8 = 0xB0) { self.kind = kind }
    private var status: UInt8 = 0
    private var pending: [UInt8] = []
    private var inSysEx = false
    mutating func receive(_ byte: UInt8) -> (channel: UInt8, controller: UInt8, value: UInt8)? {
        if byte >= 0xF8 { return nil }
        if byte == 0xF0 { inSysEx = true; status = 0; pending.removeAll(); return nil }
        if byte == 0xF7 { inSysEx = false; return nil }
        if inSysEx { return nil }
        if byte & 0x80 != 0 { status = byte < 0xF0 ? byte : 0; pending.removeAll(); return nil }
        guard status & 0xF0 == kind else { return nil }
        pending.append(byte)
        guard pending.count == 2 else { return nil }
        defer { pending.removeAll() }
        return (status & 0x0F, pending[0], pending[1])
    }
}

final class RytmMixerLink {
    var changed: (() -> Void)?
    var statusChanged: ((String) -> Void)?
    /// A note on arrived from the Rytm (its pads or sequencer) on this MIDI channel.
    var noteReceived: ((UInt8) -> Void)?
    private var noteParser = MIDIControlParser(kind: 0x90)
    /// Mac auditions (pads, SAMPLER PLAY); main thread only.
    private var gate = RytmNoteGate()
    var levels = [Int](repeating: 100, count: 13)
    var muted = [Bool](repeating: false, count: 12)
    var solo = [Bool](repeating: false, count: 12)
    var channels = [UInt8](repeating: 255, count: 13)
    /// GLOBAL > MIDI CONFIG > CHANNELS > AUTO CHANNEL (global dump @0x0B), 255 = OFF. The only channel where notes 12–59 play chromatically.
    var autoChannel: UInt8 = 255
    var mainMask = 0, fxMask = 0
    var globalReady = false, kitReady = false, settingsReady = false, ccReceive = false
    /// Rytm PORT CONFIG values from the global dump: MUTE DEST 0=INT 1=INT+EXT 2=EXT, PARAM OUTPUT 0=NRPN 1=CC; 255 = not read yet.
    var muteDest: UInt8 = 255, paramOutput: UInt8 = 255
    /// Sampler page MON (settings dump @0x1E): the inputs are audible on the Rytm only while it is ON.
    var samplerMonitor = false
    /// Sampler page SRC (settings dump @0x1C, index into `rytmSamplerSources`); 255 = not read yet.
    var samplerSource: UInt8 = 255
    /// Settings bytes to patch into the next fresh settings dump (offset → value), then the values a read-back must show.
    private var pendingSettings: [Int: UInt8] = [:]
    private var settingsExpected: [Int: UInt8]?
    private var settingsVerifyNotBefore: TimeInterval = 0
    /// The last settings write was not confirmed by the Rytm's read-back.
    private(set) var settingsWriteFailed = false
    /// A sampler MON / SRC write is waiting to be sent or confirmed.
    var settingsWritePending: Bool { !pendingSettings.isEmpty || settingsExpected != nil }
    /// Selected track on the machine (settings @0x06), nil = not read yet. Updated by the 2 s settings poll.
    private(set) var machineTrack: Int?
    /// The Rytm's own selected track changed (picked on the machine); never called for the app's own writes.
    var machineTrackChanged: ((Int) -> Void)?
    /// The last track selection the app sent, and whether the Rytm's read-back confirmed it.
    private(set) var trackSync: (track: Int, state: RytmTrackSyncState)?
    /// Selecting a track from the Mac is an undocumented settings write: after one unconfirmed try it stays off until reconnect.
    private(set) var trackWriteDisabled = false
    /// The mixer window asks for kit dumps too; the panel only needs settings (mutes).
    var pollKit = false
    private var controlParser = MIDIControlParser()
    var lastEdited = [TimeInterval](repeating: 0, count: 13)
    private(set) var controlMessagesSent = 0
    private var client = MIDIClientRef(), input = MIDIPortRef(), output = MIDIPortRef()
    private var source = MIDIEndpointRef(), destination = MIDIEndpointRef()
    private let lock = NSLock()
    private var incoming = SysExAssembler()
    private var timer: Timer?
    private var pendingRoutes: [(Bool, Int, Bool)] = []
    private var pendingExpected: [Int: UInt8]?
    private var pendingChannels: [(Int, UInt8)] = []
    private var backupSaved = false
    private var verifyNotBefore: TimeInterval = 0
    private var lastGlobalRequest: TimeInterval = 0
    init() {
        MIDIClientCreate("Rytm Mixer" as CFString, nil, nil, &client)
        MIDIOutputPortCreate(client, "Mixer controls" as CFString, &output)
        MIDIInputPortCreateWithBlock(client, "Mixer feedback" as CFString, &input) { [weak self] list, _ in self?.receive(list) }
    }
    deinit { timer?.invalidate(); if source != 0 { MIDIPortDisconnectSource(input, source) }; MIDIPortDispose(input); MIDIPortDispose(output); MIDIClientDispose(client) }
    func endpointName(_ endpoint: MIDIEndpointRef) -> String {
        var name: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let value = name?.takeRetainedValue() else { return "" }
        return (value as String).lowercased()
    }
    func connect() {
        let next = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first { endpointName($0).contains("rytm") } ?? 0
        destination = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first { endpointName($0).contains("rytm") } ?? 0
        if next != source {
            if source != 0 { MIDIPortDisconnectSource(input, source) }
            source = next; globalReady = false; kitReady = false; settingsReady = false
            machineTrack = nil; trackSync = nil; trackWriteDisabled = false
            if source != 0 { MIDIPortConnectSource(input, source, nil); request(5); request(4) }
            changed?()
        }
    }
    func refresh() {
        connect()
        guard destination != 0 else { statusChanged?("Rytm MIDI is disconnected."); return }
        request(5); request(0); request(4)
    }
    func startPolling() {
        timer?.invalidate(); refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.connect(); self.request(4); if self.pollKit { self.request(0) }
        }
    }
    func stopPolling() { timer?.invalidate(); timer = nil }
    @discardableResult func send(_ bytes: [UInt8]) -> Bool {
        guard destination != 0 || MonitorHost.midiOut != nil, !bytes.isEmpty else { return false }
        if bytes[0] & 0xF0 == 0xB0 || (bytes.count > 6 && [UInt8(0x57), 0x5D].contains(bytes[6])) { controlMessagesSent += 1 }
        return sendMIDIBytes(bytes, port: output, to: destination)
    }
    func request(_ type: Int) {
        var bytes = [UInt8](repeating: 0, count: 15)
        if type == 5 { ar_global_request_x(&bytes, 0, 0); lastGlobalRequest = Date.timeIntervalSinceReferenceDate }
        else if type == 0 { ar_kit_request_x(&bytes, 0, 0) }
        else { ar_settings_request(&bytes, 0) }
        _ = send(bytes)
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        lock.lock(); defer { lock.unlock() }
        consumeMIDIPackets(list) { byte, _ in
            if let control = controlParser.receive(byte), control.controller == 94 {
                DispatchQueue.main.async { [weak self] in self?.applyMachineMute(channel: control.channel, muted: control.value != 0) }
            }
            if let note = noteParser.receive(byte), note.value > 0 {
                DispatchQueue.main.async { [weak self] in self?.noteReceived?(note.channel) }
            }
            if let message = incoming.receive(byte) { DispatchQueue.main.async { [weak self] in self?.decode(message) } }
        }
    }
    /// One complete SysEx reply from the Rytm (internal for the self-test).
    func decode(_ data: [UInt8]) {
        guard data.count > 14, Array(data.prefix(5)) == [0xF0,0,0x20,0x3C,7] else { return }
        var raw = [UInt8](repeating: 0, count: 32768), length = UInt32(0), meta = ar_sysex_meta_t()
        let result: ar_error_t
        switch data[6] {
        case 0x57,0x5D: result = ar_global_syx_to_raw(&raw, data, UInt32(data.count), &length, &meta)
        case 0x52,0x58: result = ar_kit_syx_to_raw(&raw, data, UInt32(data.count), &length, &meta)
        case 0x56,0x5C: result = ar_settings_syx_to_raw(&raw, data, UInt32(data.count), &length, &meta)
        default: return
        }
        guard result.rawValue == 0 else { statusChanged?("Could not decode the Rytm reply. Controls stay unchanged."); return }
        if data[6] == 0x57 || data[6] == 0x5D {
            guard length >= 80 else { return }
            channels = Array(raw[0x0C..<0x18]) + [raw[0x18]]
            autoChannel = raw[0x0B]
            ccReceive = raw[0x28] != 0
            paramOutput = raw[0x20]; muteDest = raw[0x2D]
            mainMask = Int(raw[0x32]) << 8 | Int(raw[0x33]); fxMask = Int(raw[0x34]) << 8 | Int(raw[0x35])
            globalReady = true
            if let expected = pendingExpected, Date.timeIntervalSinceReferenceDate >= verifyNotBefore {
                pendingExpected = nil
                statusChanged?(expected.allSatisfy { raw[$0.key] == $0.value } ? "MIDI / routing changes verified on the Rytm." : "Read-back differs. Refresh before editing.")
            }
            if !pendingRoutes.isEmpty || !pendingChannels.isEmpty { writeRoutes(raw: Array(raw.prefix(Int(length))), meta: meta, original: data) }
        } else if data[6] == 0x52 || data[6] == 0x58 {
            guard length > 46 else { return }
            for index in 0..<13 where Date.timeIntervalSinceReferenceDate - lastEdited[index] > 1 {
                levels[index] = Int(raw[0x14 + index * 2])
            }
            kitReady = true
        } else {
            guard length > 0x1E else { return }
            let mask = Int(raw[12]) << 8 | Int(raw[13])
            samplerMonitor = raw[RytmSettingsOffset.samplerMonitor] != 0
            samplerSource = raw[RytmSettingsOffset.samplerSource]
            for index in 0..<12 where Date.timeIntervalSinceReferenceDate - lastEdited[index] > 1 { muted[index] = mask & (1 << index) != 0 }
            settingsReady = true
            if let expected = settingsExpected, Date.timeIntervalSinceReferenceDate >= settingsVerifyNotBefore {
                settingsExpected = nil
                let sampler = expected.filter { !RytmSettingsOffset.isTrack($0.key) }
                if !sampler.isEmpty {
                    settingsWriteFailed = !sampler.allSatisfy { raw[$0.key] == $0.value }
                    statusChanged?(settingsWriteFailed
                        ? "The Rytm did not take the sampler setting over MIDI. Set it on the machine: SAMPLING menu > MON / SRC."
                        : "Sampler MON / SRC confirmed by the Rytm.")
                }
                if let track = expected[RytmSettingsOffset.selectedTrack] { finishTrackWrite(Int(track), confirmed: raw[RytmSettingsOffset.selectedTrack] == track) }
            }
            reportMachineTrack(raw[RytmSettingsOffset.selectedTrack])
            if !pendingSettings.isEmpty { writeSettings(raw: Array(raw.prefix(Int(length))), meta: meta, original: data) }
        }
        changed?()
    }
    /// Mute change reported by the Rytm itself (MUTE DEST = INT+EXT): applies to every track on that MIDI channel.
    func applyMachineMute(channel: UInt8, muted isMuted: Bool) {
        var touched = false
        for index in 0..<12 where channels[index] == channel {
            muted[index] = isMuted; lastEdited[index] = Date.timeIntervalSinceReferenceDate; touched = true
        }
        if touched { changed?() }
    }
    /// Why a track cannot be played from the Mac, or nil when it can. Notes need only MIDI and the track's channel:
    /// they play with the sequencer stopped (RECEIVE NOTES on the Rytm), PARAM RECEIVE is not required.
    /// - Parameter track: Rytm track 0–11 (BD…CB).
    func padBlocker(_ track: Int) -> String? {
        guard destination != 0 else { return "Rytm MIDI is disconnected. Connect it by USB to play the pads." }
        guard globalReady, channels.indices.contains(track), channels[track] < 16 else {
            return "Waiting for the Rytm's track MIDI channels (GLOBAL > MIDI CONFIG > CHANNELS)."
        }
        return nil
    }
    /// Note on for a pad held with the mouse; `releasePad` sends its note off. Sent before any UI work for low latency.
    /// - Parameters: pad: the pad (0–11) that owns the note; channel / note: what to play; velocity: 1–127.
    /// - Returns: false when the send failed.
    func pressPad(_ pad: Int, channel: UInt8, note: UInt8, velocity: UInt8 = 100) -> Bool { send(gate.press(pad: pad, channel: channel, note: note, velocity: velocity)) }
    /// Note off for the pad's held note (skipped when a newer hit owns the note).
    func releasePad(_ pad: Int) { if let off = gate.release(pad: pad) { _ = send(off) } }
    /// Plays a track from a button like a quick pad tap: note on now, note off after `RytmNoteGate.tapLength`.
    /// - Parameters: track: Rytm track 0–11 (BD…CB); velocity: 1–127.
    /// - Returns: nil when sent, or why it could not be.
    func playPad(_ track: Int, velocity: UInt8 = 100) -> String? {
        if let blocker = padBlocker(track) { return blocker }
        let channel = channels[track]
        let (bytes, hit) = gate.tap(channel: channel, note: 36, velocity: velocity)
        guard send(bytes) else { return "MIDI send failed. Refresh the Rytm connection." }
        DispatchQueue.main.asyncAfter(deadline: .now() + RytmNoteGate.tapLength) { [weak self] in
            guard let self, let off = self.gate.noteOff(channel: channel, note: 36, hit: hit) else { return }
            _ = self.send(off)
        }
        return nil
    }
    /// Sampler MON: the Rytm's own monitoring of its audio inputs (heard on its outputs, sequencer running or not).
    func setSamplerMonitor(_ on: Bool) { writeSetting(RytmSettingsOffset.samplerMonitor, on ? 1 : 0) }
    /// Sampler SRC: what the Rytm samples from (0 = inputs L+R, 1 = L, 2 = R); does not make anything audible.
    func setSamplerSource(_ source: UInt8) {
        guard Int(source) < rytmSamplerSources.count else { return }
        writeSetting(RytmSettingsOffset.samplerSource, source)
    }
    /// Sampler THR (@0x1D, 0–127) or RLEN (@0x820, 0–8 = 1…128 steps / MAX), for the SAMPLER view; other offsets are refused.
    func setSamplerSetting(_ offset: Int, _ value: UInt8) {
        guard (offset == 0x1D && value <= 127) || (offset == 0x820 && value <= 8) else { return }
        writeSetting(offset, value)
    }
    /// Selects `track` on the machine: settings @0x06/0x07 (libanalogrytm `selected_track`) patched into a fresh settings dump.
    /// Not in Elektron's MIDI spec, so it counts only once the read-back shows it (`trackSync`).
    /// - Parameter track: 0–11.
    /// - Returns: false when nothing is sent (not connected, already selected there, or off after an unconfirmed write).
    @discardableResult func selectTrack(_ track: Int) -> Bool {
        guard (0..<12).contains(track), !trackWriteDisabled, destination != 0, settingsReady, machineTrack != track else { return false }
        trackSync = (track, .sending)
        writeSettings([RytmSettingsOffset.selectedTrack: UInt8(track), RytmSettingsOffset.selectedTrackCopy: UInt8(track)])
        return true
    }
    /// The machine's selected track from a settings dump; a change the app did not write is reported once.
    private func reportMachineTrack(_ value: UInt8) {
        guard value < 12 else { return }
        // While a track write is queued or unconfirmed, a poll may still show the old track: never echo it back.
        let writing = pendingSettings[RytmSettingsOffset.selectedTrack] != nil || settingsExpected?[RytmSettingsOffset.selectedTrack] != nil
        guard !writing, machineTrack != Int(value) else { return }
        machineTrack = Int(value)
        machineTrackChanged?(Int(value))
    }
    private func finishTrackWrite(_ track: Int, confirmed: Bool) {
        trackSync = (track, confirmed ? .confirmed : .failed)
        if confirmed { machineTrack = track } else { trackWriteDisabled = true }
        statusChanged?(confirmed ? "\(rytmPadName(track)) selected on the Rytm (confirmed by read-back)."
            : "The Rytm did not take the track selection over MIDI. Pick the track on the machine; Mac → Rytm track sync is off until reconnect.")
    }
    /// A queued or sent settings write got no answer: the sampler keys show the failure, a track write turns sync off.
    private func failSettings(_ offsets: [Int], _ text: String) {
        if offsets.contains(RytmSettingsOffset.selectedTrack), let sync = trackSync, sync.state == .sending { finishTrackWrite(sync.track, confirmed: false) }
        if offsets.contains(where: { !RytmSettingsOffset.isTrack($0) }) { settingsWriteFailed = true; statusChanged?(text) }
        changed?()
    }
    /// Queues one settings byte; it is patched into the next fresh settings dump, sent back, then verified by read-back.
    private func writeSetting(_ offset: Int, _ value: UInt8) { writeSettings([offset: value]) }
    private func writeSettings(_ changes: [Int: UInt8]) {
        guard destination != 0, settingsReady else { statusChanged?("Waiting for the Rytm's settings. Nothing was sent."); return }
        let new = changes.filter { pendingSettings[$0.key] != $0.value }
        guard !new.isEmpty else { return }
        pendingSettings.merge(new) { $1 }
        if new.keys.contains(where: { !RytmSettingsOffset.isTrack($0) }) { settingsWriteFailed = false }
        request(4)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, !self.pendingSettings.isEmpty else { return }
            let offsets = Array(self.pendingSettings.keys)
            self.pendingSettings.removeAll()
            self.failSettings(offsets, "No fresh settings reply from the Rytm. The sampler setting was not changed.")
        }
        changed?()
    }
    /// Patches the queued bytes into a settings dump that re-encodes to exactly what the Rytm sent, and sends it back.
    private func writeSettings(raw: [UInt8], meta: ar_sysex_meta_t, original: [UInt8]) {
        let changes = pendingSettings
        pendingSettings.removeAll()
        guard encodeRytmDump(raw, meta: meta, with: ar_settings_raw_to_syx) == original else {
            failSettings(Array(changes.keys), "Settings format verification failed. The sampler setting was not changed."); return
        }
        var updated = raw
        for (offset, value) in changes where updated.indices.contains(offset) { updated[offset] = value }
        guard updated != raw else { return }
        guard let encoded = encodeRytmDump(updated, meta: meta, with: ar_settings_raw_to_syx), send(encoded) else {
            failSettings(Array(changes.keys), "Could not send the settings to the Rytm."); return
        }
        settingsVerifyNotBefore = Date.timeIntervalSinceReferenceDate + 0.2; settingsExpected = changes
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.request(4) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, let expected = self.settingsExpected else { return }
            self.settingsExpected = nil
            self.failSettings(Array(expected.keys), "The Rytm did not confirm the sampler setting. Set it on the machine: SAMPLING menu > MON / SRC.")
        }
    }
    func setLevel(_ index: Int, value: Int) { guard levels.indices.contains(index), (0...127).contains(value) else { return }; if setCC(index, cc: 95, value: value) { levels[index] = value } }
    func setMute(_ index: Int, enabled: Bool) { if setCC(index, cc: 94, value: enabled ? 127 : 0) { muted[index] = enabled } }
    func setSolo(_ index: Int, enabled: Bool) { if setCC(index, cc: 93, value: enabled ? 127 : 0) { solo[index] = enabled } }
    @discardableResult private func setCC(_ index: Int, cc: UInt8, value: Int) -> Bool {
        guard globalReady, ccReceive, channels.indices.contains(index), channels[index] < 16 else {
            statusChanged?("Enable CC/NRPN Receive and a MIDI channel for this track on the Rytm."); return false
        }
        lastEdited[index] = Date.timeIntervalSinceReferenceDate
        let ok = send([0xB0 | channels[index], cc, UInt8(clamping: value)])
        if !ok { statusChanged?("MIDI send failed. Refresh the Rytm connection.") }; return ok
    }
    func setChannel(_ track: Int, value: UInt8) {
        guard globalReady, track >= 0, track < 13, value == 255 || value < 16 else { return }
        pendingChannels.append((track, value)); request(5); scheduleGlobalTimeout()
    }
    func setRoute(main: Bool, track: Int, enabled: Bool) {
        guard globalReady else { return }
        pendingRoutes.append((main, track, enabled)); request(5)
        scheduleGlobalTimeout()
    }
    private func scheduleGlobalTimeout() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, !self.pendingRoutes.isEmpty || !self.pendingChannels.isEmpty, Date.timeIntervalSinceReferenceDate - self.lastGlobalRequest >= 2.9 else { return }
            self.pendingRoutes.removeAll(); self.pendingChannels.removeAll()
            self.statusChanged?("No fresh global reply. MIDI / routing settings were not changed."); self.changed?()
        }
    }
    private func writeRoutes(raw: [UInt8], meta: ar_sysex_meta_t, original: [UInt8]) {
        guard meta.obj_nr >= 128 else { pendingRoutes.removeAll(); pendingChannels.removeAll(); statusChanged?("Refusing to overwrite a stored global slot."); return }
        guard encodeRytmDump(raw, meta: meta, with: ar_global_raw_to_syx) == original else { pendingRoutes.removeAll(); pendingChannels.removeAll(); statusChanged?("Global format verification failed; routing was not changed."); return }
        if !backupSaved {
            do {
                let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("USB Instrument Monitor/Backups")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(original).write(to: folder.appendingPathComponent("Rytm-global-\(Int(Date().timeIntervalSince1970)).syx"), options: .withoutOverwriting)
                backupSaved = true
            } catch { pendingRoutes.removeAll(); pendingChannels.removeAll(); statusChanged?("Could not save routing backup; no change sent."); return }
        }
        var updated = raw
        var main = Int(raw[0x32]) << 8 | Int(raw[0x33]), fx = Int(raw[0x34]) << 8 | Int(raw[0x35])
        for (isMain, track, on) in pendingRoutes {
            if isMain { main = on ? main | (1 << track) : main & ~(1 << track) }
            else { fx = on ? fx | (1 << track) : fx & ~(1 << track) }
        }
        pendingRoutes.removeAll()
        for (track, channel) in pendingChannels { updated[track == 12 ? 0x18 : 0x0C + track] = channel }
        pendingChannels.removeAll()
        updated[0x32] = UInt8(main >> 8); updated[0x33] = UInt8(main & 255)
        updated[0x34] = UInt8(fx >> 8); updated[0x35] = UInt8(fx & 255)
        guard let encoded = encodeRytmDump(updated, meta: meta, with: ar_global_raw_to_syx) else { return }
        if send(encoded) { verifyNotBefore = Date.timeIntervalSinceReferenceDate + 0.2; pendingExpected = Dictionary(uniqueKeysWithValues: (0..<raw.count).filter { raw[$0] != updated[$0] }.map { ($0, updated[$0]) }); DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.request(5) } }
        else { statusChanged?("Could not send global routing.") }
    }
}
