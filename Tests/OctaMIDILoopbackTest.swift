import CoreMIDI
import Foundation

/// Bytes a virtual destination received, written on the CoreMIDI thread and read on the main thread.
private final class OctaLoopbackCapture {
    private let lock = NSLock()
    private var stored: [UInt8] = []
    func append(_ byte: UInt8) { lock.lock(); stored.append(byte); lock.unlock() }
    var bytes: [UInt8] { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Runs the main run loop until `done` holds or `seconds` pass, so CoreMIDI setup changes and the link's main-queue
/// callbacks are delivered.
private func octaLoopbackWait(_ seconds: TimeInterval = 2, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}

/// `--octa-loopback-test`: drives the real `OctaRemoteLink` through two virtual CoreMIDI ports picked by unique ID,
/// as a DIN interface would be. The ports are named "AvoLoop …" so no Octatrack client (AUTO matches "octatrack") and
/// never the unit itself is involved. Proves the protocol path, not the hardware.
/// - Returns: one PASS or FAIL line per check.
func octaMIDILoopbackTest() -> [String] {
    var client = MIDIClientRef(), unitOut = MIDIEndpointRef(), unitIn = MIDIEndpointRef()
    let capture = OctaLoopbackCapture()
    guard MIDIClientCreate("AvoLoop test" as CFString, nil, nil, &client) == noErr,
          MIDISourceCreate(client, "AvoLoop Unit Out" as CFString, &unitOut) == noErr,
          MIDIDestinationCreateWithBlock(client, "AvoLoop Unit In" as CFString, &unitIn, { list, _ in
              consumeMIDIPackets(list) { byte, _ in capture.append(byte) }
          }) == noErr else { return ["FAIL: Octatrack loopback: could not create virtual ports"] }
    defer { MIDIEndpointDispose(unitOut); MIDIEndpointDispose(unitIn); MIDIClientDispose(client) }

    var results: [String] = []
    func check(_ ok: Bool, _ what: String) { results.append("\(ok ? "PASS" : "FAIL"): Octatrack loopback: \(what)") }

    let link = OctaRemoteLink(choice: OctaMIDIPortChoice(source: OctaMIDIPorts.uniqueID(unitOut), destination: OctaMIDIPorts.uniqueID(unitIn)),
                              persists: false)
    check(octaLoopbackWait { link.connect(); return link.isConnected && link.isListening }
          && link.outputLabel == "DIN · AvoLoop Unit In", "manual IN/OUT picked by unique ID, labelled DIN")

    // Mac → unit: exactly the bytes sent, once.
    var sentCallbacks = 0
    link.onSent = { _ in sentCallbacks += 1 }
    let outgoing = OctaRemoteMessage.cc(OctaRemoteCC.crossfader, 100, channel: 10) + OctaRemoteMessage.pattern(bank: 9, pattern: 3, channel: 10)
    link.send(OctaRemoteMessage.cc(OctaRemoteCC.crossfader, 100, channel: 10))
    link.send(OctaRemoteMessage.pattern(bank: 9, pattern: 3, channel: 10))
    check(octaLoopbackWait { capture.bytes.count >= outgoing.count } && capture.bytes == outgoing && sentCallbacks == 2,
          "Mac → unit bytes arrive unchanged and once (XF CC48, CC0 + PC J04)")

    // Unit → Mac: clock is counted, not decoded; CCs and PC decode in order.
    var received: [OctaRemoteIncoming] = [], clocked = false
    link.onMessage = { received.append($0) }
    link.onClock = { clocked = true }
    let unitBytes: [UInt8] = [0xF8, 0xBA, 48, 33, 0xF8, 0xB1, 16, 7, 0xC0, 5, 0xFA]
    var list = MIDIPacketList()
    unitBytes.withUnsafeBufferPointer { data in
        let first = MIDIPacketListInit(&list)
        _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, first, 0, data.count, data.baseAddress!)
    }
    MIDIReceived(unitOut, &list)
    let expected: [OctaRemoteIncoming] = [.control(channel: 11, number: 48, value: 33), .control(channel: 2, number: 16, value: 7),
                                          .program(channel: 1, number: 5), .transport(0xFA)]
    check(octaLoopbackWait { received.count >= expected.count } && received == expected && clocked,
          "unit → Mac CC / PC / Start decoded, clock reported")

    var state = OctaRemoteState()
    received.forEach { state.apply($0, channels: OctaRemoteChannels()) }
    check(state.crossfader == 33 && state.isConfirmed(.crossfader) && state.knobs[1][0][0] == 7 && state.pattern == 5,
          "received values become confirmed state (XF 33, T2 SRC A 7, pattern A06)")
    _ = octaLoopbackWait(0.2) { false }
    check(capture.bytes == outgoing, "nothing received is sent back (no feedback loop)")

    link.choice.offline = true
    check(!link.send(OctaRemoteMessage.cc(OctaRemoteCC.mute, 127, channel: 1)) && !link.isConnected && link.isListening
          && capture.bytes == outgoing, "offline sends nothing and keeps listening")
    return results
}

/// Registers `--octa-loopback-test` here, not in OctaMachine.swift, so builds without Tests/ (the AvocadoRytm plug-in) never name it.
final class OctaMIDILoopbackRegistration: MonitorMachineRegistration {
    override class var entry: MonitorMachineEntry {
        MonitorMachineEntry(order: 4, selfTest: {}, commands: [
            MachineCommand(flag: "--octa-loopback-test", argumentCount: 0) { _ in
                let lines = octaMIDILoopbackTest()
                lines.forEach { print($0) }
                exit(lines.allSatisfy { $0.hasPrefix("PASS") } ? 0 : 1)
            }
        ])
    }
}
