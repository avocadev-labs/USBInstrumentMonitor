import Foundation
import CoreMIDI

/// Read-only MIDI for the PADS view's SCNE / PERF inspector: the kit work buffer (SysEx 0x58) for the lock pools and base values,
/// the global dump for the PERF channel, and the Rytm's Performance CCs as live pad pressure. Own CoreMIDI client, like
/// `RytmSamplerLink`; sends only dump requests, never a dump, CC or note.
final class RytmMacroLink {
    /// Performance pad 1–12 → CC on the PERF channel (manual appendix C.4; CC 38 is skipped).
    static let perfCCs: [UInt8] = [35, 36, 37, 39, 40, 41, 42, 43, 44, 45, 46, 47]
    /// A pad with no pressure CC for this long is drawn at rest again.
    static let pressureHold: TimeInterval = 1.5

    var changed: (() -> Void)?
    var pressureChanged: (() -> Void)?
    /// Last decoded kit work buffer; nil = not read since the Rytm connected.
    private(set) var kit: [UInt8]?
    private(set) var kitReadAt: TimeInterval = 0
    /// GLOBAL > MIDI CONFIG > CHANNELS > PERF CHANNEL (global dump @0x1B); nil = OFF or not read.
    private(set) var perfChannel: UInt8?
    private(set) var globalRead = false
    /// Pressure 0–1 per performance pad from the Rytm's CCs, and when it arrived.
    private(set) var pressure = [Double](repeating: 0, count: 12)
    private(set) var pressureAt = [TimeInterval](repeating: 0, count: 12)
    private var client = MIDIClientRef(), input = MIDIPortRef(), output = MIDIPortRef()
    private var source = MIDIEndpointRef(), destination = MIDIEndpointRef()
    private var assembler = SysExAssembler()
    private var controls = MIDIControlParser()
    private let lock = NSLock()
    private var pollTimer: Timer?
    private var globalDue: TimeInterval = 0

    init() {
        MIDIClientCreate("Rytm Macros" as CFString, nil, nil, &client)
        MIDIOutputPortCreate(client, "Macro requests" as CFString, &output)
        MIDIInputPortCreateWithBlock(client, "Macro read-back" as CFString, &input) { [weak self] list, _ in self?.receive(list) }
    }
    deinit {
        pollTimer?.invalidate()
        if source != 0 { MIDIPortDisconnectSource(input, source) }
        MIDIPortDispose(input); MIDIPortDispose(output); MIDIClientDispose(client)
    }

    var connected: Bool { destination != 0 && source != 0 }
    /// A pad's pressure while it is fresh, else nil (no live information).
    func livePressure(pad: Int) -> Double? {
        Date.timeIntervalSinceReferenceDate - pressureAt[pad] < Self.pressureHold ? pressure[pad] : nil
    }
    /// Reads the kit every 1.5 s and the global dump every 5 s while SCNE or PERF is shown; idle otherwise.
    /// Idempotent: layout calls it on every pass, and only a change starts or stops the timer.
    func setActive(_ on: Bool) {
        guard on != (pollTimer != nil) else { return }
        pollTimer?.invalidate(); pollTimer = nil
        guard on else { return }
        poll()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common); pollTimer = timer
    }
    private func endpointIsRytm(_ endpoint: MIDIEndpointRef) -> Bool {
        var name: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let value = name?.takeRetainedValue() else { return false }
        return (value as String).lowercased().contains("rytm")
    }
    private func connect() {
        let next = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first(where: endpointIsRytm) ?? 0
        destination = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first(where: endpointIsRytm) ?? 0
        guard next != source else { return }
        if source != 0 { MIDIPortDisconnectSource(input, source) }
        source = next; kit = nil; globalRead = false; perfChannel = nil; globalDue = 0
        if source != 0 { MIDIPortConnectSource(input, source, nil) }
        changed?()
    }
    private func poll() {
        connect()
        guard connected else { return }
        request { ar_kit_request_x(&$0, 0, 0) }
        let now = Date.timeIntervalSinceReferenceDate
        if now >= globalDue { globalDue = now + 5; request { ar_global_request_x(&$0, 0, 0) } }
    }
    private func request(_ fill: (inout [UInt8]) -> Void) {
        var bytes = [UInt8](repeating: 0, count: 15); fill(&bytes)
        _ = sendMIDIBytes(bytes, port: output, to: destination)
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        lock.lock(); defer { lock.unlock() }
        consumeMIDIPackets(list) { byte, _ in
            if let control = controls.receive(byte), let pad = Self.perfCCs.firstIndex(of: control.controller) {
                DispatchQueue.main.async { [weak self] in self?.applyPressure(pad: pad, channel: control.channel, value: control.value) }
            }
            if let message = assembler.receive(byte) { DispatchQueue.main.async { [weak self] in self?.decode(message) } }
        }
    }
    private func applyPressure(pad: Int, channel: UInt8, value: UInt8) {
        // Only the PERF channel carries performance pressure; the same CC numbers mean nothing else to the panel.
        guard let perfChannel, channel == perfChannel else { return }
        pressure[pad] = Double(value) / 127; pressureAt[pad] = Date.timeIntervalSinceReferenceDate
        pressureChanged?()
    }
    private func decode(_ data: [UInt8]) {
        guard data.count > 14, Array(data.prefix(5)) == [0xF0, 0, 0x20, 0x3C, 7] else { return }
        var raw = [UInt8](repeating: 0, count: 32768), length = UInt32(0), meta = ar_sysex_meta_t()
        switch data[6] {
        case 0x58:
            guard ar_kit_syx_to_raw(&raw, data, UInt32(data.count), &length, &meta).rawValue == 0 else { return }
            kit = Array(raw.prefix(Int(length))); kitReadAt = Date.timeIntervalSinceReferenceDate
        case 0x57, 0x5D:
            guard ar_global_syx_to_raw(&raw, data, UInt32(data.count), &length, &meta).rawValue == 0, length > 0x1B else { return }
            perfChannel = raw[0x1B] < 16 ? raw[0x1B] : nil; globalRead = true
        default: return
        }
        changed?()
    }
}
