import Foundation
import CoreMIDI

// Which Deluge is on the other end of the cable, and whether it answers. Verified on the connected unit (c1.3.0, 2026-11-04):
// - CoreMIDI shows three endpoints each way, "Deluge Port 1/2/3"; every port answers sysex on the same port it was asked.
// - Port 1 carries notes, CCs, clock and MIDI Follow feedback; port 3 never sends channel messages, so Follow uses port 1.
// - Identity Request `F0 7E 7F 06 01 F7` → `F0 7E 7F 06 02 00 21 7B 01 00 00 00 <major> <minor> <patch> 00 F7`
//   (src/deluge/io/midi/midi_engine.cpp `midiSysexReceived`): the release only, not the build hash.
// - Ping `F0 00 21 7B 01 00 F7` → pong `F0 00 21 7B 01 7F 00 F7`.

enum DelugeDevice {
    /// The port MIDI Follow notes / CCs go out on and feedback comes back on.
    static let followPort = 1
    static let identityRequest: [UInt8] = [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]
    static let pingRequest: [UInt8] = [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x00, 0xF7]
    /// Seconds between liveness pings while connected.
    static let pingInterval: TimeInterval = 5
    /// Pings in a row without any sysex back before the link counts as silent.
    static let missedLimit = 2
    /// The same CC value again within this time is not resent (knob drags repeat values).
    static let repeatWindow: TimeInterval = 0.25
}

struct DelugeFirmwareVersion: Equatable {
    let major: Int, minor: Int, patch: Int
    var text: String { "\(major).\(minor).\(patch)" }
}

/// What the Mac knows about the link.
enum DelugeLinkState: Equatable {
    /// No Deluge MIDI port.
    case absent
    /// Ports exist but nothing answered the identity request or the last pings.
    case silent
    /// Answering; the version is nil until the identity reply arrives.
    case online(DelugeFirmwareVersion?)
}

func delugeEndpointName(_ endpoint: MIDIEndpointRef) -> String {
    var name: Unmanaged<CFString>?
    guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let value = name?.takeRetainedValue() else { return "" }
    return value as String
}

/// The endpoint named "… Port `port`" among the Deluge endpoints, else the first one (firmware or macOS naming it otherwise).
/// - Parameter names: display names, in CoreMIDI order.
/// - Returns: the index into `names`, nil when no name contains "deluge".
func delugePortIndex(_ names: [String], port: Int) -> Int? {
    let deluges = names.indices.filter { names[$0].lowercased().contains("deluge") }
    return deluges.first { names[$0].lowercased().hasSuffix("port \(port)") } ?? deluges.first
}

/// The firmware release from an identity reply; nil for any other message.
func parseDelugeIdentity(_ message: [UInt8]) -> DelugeFirmwareVersion? {
    let header: [UInt8] = [0xF0, 0x7E, 0x7F, 0x06, 0x02, 0x00, 0x21, 0x7B]
    guard message.count >= 17, Array(message.prefix(8)) == header, message.last == 0xF7 else { return nil }
    return DelugeFirmwareVersion(major: Int(message[12]), minor: Int(message[13]), patch: Int(message[14]))
}

func isDelugePong(_ message: [UInt8]) -> Bool { message.prefix(6) == [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x7F] }

/// Link state from port changes, ping ticks and replies. Pure: callers send what it returns.
struct DelugeLinkHealth {
    private(set) var state = DelugeLinkState.absent
    private var version: DelugeFirmwareVersion?
    private var unanswered = 0

    /// - Returns: the messages to send now (identity request on a new connection).
    mutating func ports(found: Bool) -> [[UInt8]] {
        guard found else { state = .absent; version = nil; unanswered = 0; return [] }
        guard state == .absent else { return [] }
        state = .silent; unanswered = 1
        return [DelugeDevice.identityRequest]
    }
    /// Once per ping interval. - Returns: the messages to send.
    mutating func tick() -> [[UInt8]] {
        guard state != .absent else { return [] }
        unanswered += 1
        if unanswered > DelugeDevice.missedLimit { state = .silent }
        return version == nil ? [DelugeDevice.identityRequest, DelugeDevice.pingRequest] : [DelugeDevice.pingRequest]
    }
    /// Any sysex from the Deluge proves the link; an identity reply also names the release.
    mutating func received(_ message: [UInt8]) {
        guard state != .absent, message.first == 0xF0 else { return }
        if let identified = parseDelugeIdentity(message) { version = identified }
        unanswered = 0
        state = .online(version)
    }
}

/// Drops a CC that repeats the value last sent for it within `DelugeDevice.repeatWindow`. Feedback from the Deluge never passes
/// through here (knob values set from feedback don't fire `onChange`), so nothing the Deluge reports is sent back to it.
struct DelugeRepeatFilter {
    private var last: [Int: (value: Int, at: TimeInterval)] = [:]
    /// - Returns: whether to send `value` for `cc` on `channel` at `time` (seconds, monotonic).
    mutating func shouldSend(channel: Int, cc: UInt8, value: Int, at time: TimeInterval) -> Bool {
        let key = channel << 8 | Int(cc)
        if let previous = last[key], previous.value == value, time - previous.at < DelugeDevice.repeatWindow { return false }
        last[key] = (value, time)
        return true
    }
    mutating func reset() { last = [:] }
}

/// Port choice, identity parsing, health transitions and the repeat filter; returns one PASS line.
func delugeDeviceSelfTest() -> String {
    let names = ["IAC Bus 1", "Deluge Port 1", "Deluge Port 2", "Deluge Port 3"]
    precondition(delugePortIndex(names, port: 1) == 1 && delugePortIndex(names, port: 3) == 3, "port by name")
    precondition(delugePortIndex(["IAC", "Deluge"], port: 1) == 1 && delugePortIndex(["IAC"], port: 1) == nil, "fallback, none")
    let reply: [UInt8] = [0xF0, 0x7E, 0x7F, 0x06, 0x02, 0x00, 0x21, 0x7B, 0x01, 0x00, 0x00, 0x00, 0x01, 0x03, 0x00, 0x00, 0xF7]
    precondition(parseDelugeIdentity(reply)?.text == "1.3.0", "identity reply as the connected Deluge sent it")
    precondition(parseDelugeIdentity(DelugeDevice.pingRequest) == nil && isDelugePong([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x7F, 0x00, 0xF7]))

    var health = DelugeLinkHealth()
    precondition(health.ports(found: true) == [DelugeDevice.identityRequest] && health.state == .silent, "new port: identify")
    precondition(health.ports(found: true).isEmpty, "same ports: nothing new")
    health.received([0xF0, 0x00, 0x21, 0x7B, 0x01, 0x7F, 0x00, 0xF7])
    precondition(health.state == .online(nil) && health.tick() == [DelugeDevice.identityRequest, DelugeDevice.pingRequest], "pong: online")
    health.received(reply)
    precondition(health.state == .online(DelugeFirmwareVersion(major: 1, minor: 3, patch: 0)) && health.tick() == [DelugeDevice.pingRequest])
    _ = health.tick(); _ = health.tick()
    precondition(health.state == .silent, "missed pings: silent")
    _ = health.ports(found: false)
    precondition(health.state == .absent && health.tick().isEmpty, "unplugged: absent, no pings")

    var filter = DelugeRepeatFilter()
    precondition(filter.shouldSend(channel: 15, cc: 74, value: 64, at: 0) && !filter.shouldSend(channel: 15, cc: 74, value: 64, at: 0.1))
    precondition(filter.shouldSend(channel: 15, cc: 74, value: 65, at: 0.15) && filter.shouldSend(channel: 15, cc: 74, value: 65, at: 1))
    precondition(filter.shouldSend(channel: 14, cc: 74, value: 65, at: 1), "per channel")
    return "PASS: Deluge device: Port 1 by name, identity 1.3.0, ping health absent/silent/online, repeated CCs dropped"
}
