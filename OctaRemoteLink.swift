import CoreMIDI

/// CoreMIDI connection to the Octatrack's USB MIDI port (octabam mirrors it to DIN) for the remote window.
/// Owns its own client so the remote never disturbs the panel's transport and clock.
final class OctaRemoteLink {
    private var client = MIDIClientRef()
    private var output = MIDIPortRef()
    private var input = MIDIPortRef()
    private var source = MIDIEndpointRef()
    private var destination = MIDIEndpointRef()
    private var parser = OctaRemoteParser()
    /// Called on the main queue for every complete message from the unit.
    var onMessage: ((OctaRemoteIncoming) -> Void)?
    /// Called on the main queue when the port appears or disappears.
    var onConnection: ((Bool) -> Void)?
    var isConnected: Bool { destination != 0 }

    init() {
        guard MIDIClientCreateWithBlock("USB Instrument Monitor Octatrack Remote" as CFString, &client, { [weak self] _ in
            DispatchQueue.main.async { self?.connect() }
        }) == noErr else { return }
        _ = MIDIOutputPortCreate(client, "Remote" as CFString, &output)
        _ = MIDIInputPortCreateWithBlock(client, "Remote feedback" as CFString, &input) { [weak self] list, _ in
            self?.receive(list)
        }
        connect()
    }
    deinit {
        if source != 0 { MIDIPortDisconnectSource(input, source) }
        [input, output].filter { $0 != 0 }.forEach { MIDIPortDispose($0) }
        if client != 0 { MIDIClientDispose(client) }
    }
    private func name(_ endpoint: MIDIEndpointRef) -> String {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &value) == noErr,
              let string = value?.takeRetainedValue() else { return "" }
        return (string as String).lowercased()
    }
    /// Finds the Octatrack's endpoints again; called on start and on every CoreMIDI setup change.
    func connect() {
        let newSource = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first { name($0).contains("octatrack") } ?? 0
        let wasConnected = isConnected
        destination = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first { name($0).contains("octatrack") } ?? 0
        if source != newSource {
            if source != 0 { MIDIPortDisconnectSource(input, source) }
            source = newSource
            if source != 0, input != 0, MIDIPortConnectSource(input, source, nil) != noErr { source = 0 }
        }
        if wasConnected != isConnected { onConnection?(isConnected) }
    }
    /// Sends one or more complete MIDI messages.
    /// - Parameter bytes: raw channel or realtime bytes.
    /// - Returns: false when the Octatrack is not connected or CoreMIDI refused the packet.
    @discardableResult func send(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty, destination != 0, output != 0 else { return false }
        var list = MIDIPacketList()
        return withUnsafeMutablePointer(to: &list) { pointer in
            let first = MIDIPacketListInit(pointer)
            return bytes.withUnsafeBufferPointer { data in
                _ = MIDIPacketListAdd(pointer, MemoryLayout<MIDIPacketList>.size, first, 0, data.count, data.baseAddress!)
                return MIDISend(output, destination, pointer) == noErr
            }
        }
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        var messages: [OctaRemoteIncoming] = []
        consumeMIDIPackets(list) { byte, _ in if let message = parser.receive(byte) { messages.append(message) } }
        guard !messages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in messages.forEach { self?.onMessage?($0) } }
    }
}
