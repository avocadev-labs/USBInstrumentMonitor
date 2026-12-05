import CoreMIDI

/// Which CoreMIDI ports talk to the Octatrack: AUTO = the OctaBAM USB port by name, or ports the user picked (a DIN
/// interface wired to the unit's MIDI IN/OUT). The remote and the transport/clock share it, so they never split
/// across two ports; octabam mirrors USB to DIN, so listening to one source only also keeps messages from doubling.
struct OctaMIDIPortChoice: Equatable {
    /// CoreMIDI unique IDs of the picked ports; nil = AUTO.
    var source: MIDIUniqueID?
    var destination: MIDIUniqueID?
    /// Sends nothing to the unit (remote, transport and clock); incoming MIDI still updates the panel.
    var offline = false

    static let changed = Notification.Name("local.monitor.octaPortsChanged")
    private static let sourceKey = "octaMIDISource", destinationKey = "octaMIDIDestination", offlineKey = "octaMIDIOffline"

    /// The stored choice.
    static func load() -> OctaMIDIPortChoice {
        let defaults = monitorDefaults
        func id(_ key: String) -> MIDIUniqueID? { defaults.object(forKey: key).flatMap { ($0 as? NSNumber)?.int32Value } }
        return OctaMIDIPortChoice(source: id(sourceKey), destination: id(destinationKey), offline: defaults.bool(forKey: offlineKey))
    }
    /// Stores the choice and tells every Octatrack MIDI client to reconnect.
    func save() {
        let defaults = monitorDefaults
        for (key, value) in [(Self.sourceKey, source), (Self.destinationKey, destination)] {
            if let value { defaults.set(Int(value), forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.set(offline, forKey: Self.offlineKey)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// CoreMIDI endpoint lookup for the Octatrack.
enum OctaMIDIPorts {
    static func name(_ endpoint: MIDIEndpointRef) -> String {
        var value: Unmanaged<CFString>?
        guard endpoint != 0, MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &value) == noErr,
              let string = value?.takeRetainedValue() else { return "" }
        return string as String
    }
    static func uniqueID(_ endpoint: MIDIEndpointRef) -> MIDIUniqueID {
        var id: MIDIUniqueID = 0
        MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id)
        return id
    }
    static var sources: [MIDIEndpointRef] { (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) } }
    static var destinations: [MIDIEndpointRef] { (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) } }
    /// The OctaBAM USB port enumerates as "Elektron Octatrack DPS-1".
    static func isOctatrackUSB(_ endpoint: MIDIEndpointRef) -> Bool { name(endpoint).lowercased().contains("octatrack") }

    /// The picked endpoint, or the USB port for AUTO. A picked port that is absent resolves to none: falling back to
    /// USB would send twice once the DIN port comes back.
    static func resolve(_ id: MIDIUniqueID?, in endpoints: [MIDIEndpointRef]) -> MIDIEndpointRef {
        guard let id else { return endpoints.first(where: isOctatrackUSB) ?? 0 }
        return endpoints.first { uniqueID($0) == id } ?? 0
    }
    static func source(for choice: OctaMIDIPortChoice) -> MIDIEndpointRef { resolve(choice.source, in: sources) }
    static func destination(for choice: OctaMIDIPortChoice) -> MIDIEndpointRef {
        choice.offline ? 0 : resolve(choice.destination, in: destinations)
    }
    /// "USB · Elektron Octatrack DPS-1" for the OctaBAM port, "DIN · <interface>" for any other port, "" for none.
    static func label(_ endpoint: MIDIEndpointRef) -> String {
        endpoint == 0 ? "" : "\(isOctatrackUSB(endpoint) ? "USB" : "DIN") · \(name(endpoint))"
    }
}
