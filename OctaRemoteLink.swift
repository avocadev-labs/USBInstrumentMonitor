import CoreMIDI

/// CoreMIDI connection to the Octatrack for the remote: the OctaBAM USB port (which mirrors DIN) or the ports picked in
/// `OctaMIDIPortChoice`. Owns its own client so the remote never disturbs the panel's transport and clock.
final class OctaRemoteLink {
    private var client = MIDIClientRef()
    private var output = MIDIPortRef()
    private var input = MIDIPortRef()
    private var source = MIDIEndpointRef()
    private var destination = MIDIEndpointRef()
    private var parser = OctaRemoteParser()
    /// CoreMIDI-thread only: when `onClock` last fired, so 24 PPQN never floods the main queue.
    private var lastClockReport: TimeInterval = 0
    private let persists: Bool
    /// Ports in use; setting it reconnects (and stores it, unless this link was made for a test).
    var choice: OctaMIDIPortChoice {
        didSet { if persists { choice.save() } else { connect() } }
    }
    /// Called on the main queue for every complete message from the unit.
    var onMessage: ((OctaRemoteIncoming) -> Void)?
    /// Called on the main queue for every message this link sent.
    var onSent: (([UInt8]) -> Void)?
    /// Called on the main queue at most four times a second while the unit sends MIDI clock.
    var onClock: (() -> Void)?
    /// Called on the main queue when the ports appear, disappear or change.
    var onConnection: ((Bool) -> Void)?
    var isConnected: Bool { destination != 0 }
    var isListening: Bool { source != 0 }
    var inputLabel: String { OctaMIDIPorts.label(source) }
    var outputLabel: String { OctaMIDIPorts.label(destination) }

    /// - Parameters:
    ///   - choice: ports to use; the stored choice when nil.
    ///   - persists: false for tests: the choice is never written to the settings.
    init(choice: OctaMIDIPortChoice? = nil, persists: Bool = true) {
        self.choice = choice ?? .load()
        self.persists = persists
        guard MIDIClientCreateWithBlock("USB Instrument Monitor Octatrack Remote" as CFString, &client, { [weak self] _ in
            DispatchQueue.main.async { self?.connect() }
        }) == noErr else { return }
        _ = MIDIOutputPortCreate(client, "Remote" as CFString, &output)
        _ = MIDIInputPortCreateWithBlock(client, "Remote feedback" as CFString, &input) { [weak self] list, _ in
            self?.receive(list)
        }
        if persists {
            NotificationCenter.default.addObserver(forName: OctaMIDIPortChoice.changed, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                let stored = OctaMIDIPortChoice.load()
                if stored != self.choice { self.choice = stored } else { self.connect() }
            }
        }
        connect()
    }
    deinit {
        NotificationCenter.default.removeObserver(self)
        if source != 0 { MIDIPortDisconnectSource(input, source) }
        [input, output].filter { $0 != 0 }.forEach { MIDIPortDispose($0) }
        if client != 0 { MIDIClientDispose(client) }
    }
    /// Finds the ports again; called on start, on every CoreMIDI setup change and when the choice changes.
    func connect() {
        let newSource = OctaMIDIPorts.source(for: choice), newDestination = OctaMIDIPorts.destination(for: choice)
        let changed = newSource != source || newDestination != destination
        destination = newDestination
        if source != newSource {
            if source != 0 { MIDIPortDisconnectSource(input, source) }
            source = newSource
            if source != 0, input != 0, MIDIPortConnectSource(input, source, nil) != noErr { source = 0 }
        }
        if changed { onConnection?(isConnected) }
    }
    /// Sends one or more complete MIDI messages.
    /// - Parameter bytes: raw channel or realtime bytes.
    /// - Returns: false when offline, the port is absent or CoreMIDI refused the packet.
    @discardableResult func send(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty, destination != 0, output != 0 else { return false }
        var list = MIDIPacketList()
        let sent = withUnsafeMutablePointer(to: &list) { pointer in
            let first = MIDIPacketListInit(pointer)
            return bytes.withUnsafeBufferPointer { data in
                _ = MIDIPacketListAdd(pointer, MemoryLayout<MIDIPacketList>.size, first, 0, data.count, data.baseAddress!)
                return MIDISend(output, destination, pointer) == noErr
            }
        }
        if sent { onSent?(bytes) }
        return sent
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        var messages: [OctaRemoteIncoming] = [], clocked = false
        consumeMIDIPackets(list) { byte, _ in
            if byte == 0xF8 { clocked = true }
            if let message = parser.receive(byte) { messages.append(message) }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let reportClock = clocked && now - lastClockReport > 0.25
        if reportClock { lastClockReport = now }
        guard !messages.isEmpty || reportClock else { return }
        DispatchQueue.main.async { [weak self] in
            if reportClock { self?.onClock?() }
            messages.forEach { self?.onMessage?($0) }
        }
    }
}
