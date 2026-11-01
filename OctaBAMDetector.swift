import CoreAudio
import Foundation

/// One CoreAudio device as the OctaBAM check sees it.
struct CoreAudioDeviceInfo: Equatable {
    let uid: String
    let name: String
    let manufacturer: String
    let model: String
    let transport: UInt32
    let inputChannels: Int
    let alive: Bool
}

/// Elektron's USB vendor ID as it appears in a CoreAudio model UID (`Product:VID:PID`).
private let elektronVendorTag = ":1935:"

/// The connected OctaBAM USB audio device, or nil.
///
/// A stock Octatrack MKII also enumerates as "Elektron Octatrack DPS-1" (USB MIDI and card mode), but it never
/// publishes a CoreAudio device; only the octabam firmware adds the audio interface. So the proof is a live,
/// USB-transport CoreAudio device naming the Octatrack and an Elektron vendor that has input channels. Aggregate
/// and virtual devices are ignored even when their name mentions the Octatrack, and MIDI is never consulted.
/// - Parameter devices: every CoreAudio device currently published.
/// - Returns: the OctaBAM device, or nil when none can be positively identified.
func identifyOctaBAM(_ devices: [CoreAudioDeviceInfo]) -> CoreAudioDeviceInfo? {
    devices.first { device in
        let text = [device.name, device.model, device.manufacturer].joined(separator: " ").lowercased()
        let elektron = text.contains("elektron") || device.model.uppercased().contains(elektronVendorTag)
        return device.transport == kAudioDeviceTransportTypeUSB && device.alive && device.inputChannels >= 2
            && text.contains("octatrack") && elektron
    }
}

/// Reads CoreAudio's device list and reports OctaBAM arrivals and departures while the app runs.
enum OctaBAMDetector {
    /// - Returns: the OctaBAM device connected right now, or nil.
    static func current() -> CoreAudioDeviceInfo? { identifyOctaBAM(devices()) }

    /// Calls `changed` on the main queue whenever the system's audio device list changes (plug, unplug, re-enumeration).
    /// - Parameter changed: run once per burst of changes; the listener lives as long as the app.
    static func observe(_ changed: @escaping () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pending = false
        // A replug publishes several device-list changes in a row; one check after they settle is enough.
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            guard !pending else { return }
            pending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { pending = false; changed() }
        }
    }

    private static func devices() -> [CoreAudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.map { id in
            CoreAudioDeviceInfo(uid: string(id, kAudioDevicePropertyDeviceUID), name: string(id, kAudioObjectPropertyName),
                                manufacturer: string(id, kAudioObjectPropertyManufacturer), model: string(id, kAudioDevicePropertyModelUID),
                                transport: number(id, kAudioDevicePropertyTransportType), inputChannels: inputChannels(id),
                                alive: number(id, kAudioDevicePropertyDeviceIsAlive) != 0)
        }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let text = value?.takeRetainedValue() else { return "" }
        return text as String
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func inputChannels(_ id: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// Self-test: the identification rule, without hardware.
func testOctaBAMIdentification() {
    let usb = kAudioDeviceTransportTypeUSB
    func device(_ name: String, manufacturer: String = "Elektron", model: String = "Octatrack DPS-1", transport: UInt32 = usb,
                inputs: Int = 20, alive: Bool = true) -> CoreAudioDeviceInfo {
        CoreAudioDeviceInfo(uid: name, name: name, manufacturer: manufacturer, model: model, transport: transport, inputChannels: inputs, alive: alive)
    }
    let octabam = device("Elektron Octatrack DPS-1")
    precondition(identifyOctaBAM([octabam]) == octabam, "20-channel octabam is found")
    precondition(identifyOctaBAM([device("Octatrack", manufacturer: "", model: "Octatrack DPS-1:1935:0011", inputs: 2)]) != nil,
                 "Elektron vendor ID in the model UID counts; a 2-channel full-speed enumeration is still octabam")
    precondition(identifyOctaBAM([]) == nil, "no devices = unavailable (a stock Octatrack publishes none)")
    precondition(identifyOctaBAM([device("Elektron Octatrack DPS-1", inputs: 0)]) == nil, "output-only or channel-less = unavailable")
    precondition(identifyOctaBAM([device("Elektron Octatrack DPS-1", alive: false)]) == nil, "a device going away is not connected")
    precondition(identifyOctaBAM([device("Octa Aggregate", manufacturer: "Apple Inc.", transport: kAudioDeviceTransportTypeAggregate)]) == nil,
                 "an aggregate containing the Octatrack is not the interface")
    precondition(identifyOctaBAM([device("Octatrack Loopback", manufacturer: "Rogue Amoeba", model: "Loopback", transport: kAudioDeviceTransportTypeVirtual)]) == nil,
                 "a virtual device named after the Octatrack is ignored")
    precondition(identifyOctaBAM([device("Analog Rytm", manufacturer: "Elektron Music Machines MAV AB", model: "Analog Rytm MKII", inputs: 12)]) == nil,
                 "another Elektron USB audio device is not octabam")
    print("PASS: OctaBAM detection: live USB CoreAudio input device naming Octatrack + Elektron; aggregates, virtual, Rytm and no device = unavailable")
}
