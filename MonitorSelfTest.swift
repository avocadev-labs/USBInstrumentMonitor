import Cocoa
import CoreMIDI

/// Self-tests of the shared core: channel selection, mixing, MIDI transport and clock, tap tempo, keys.
/// Machine self-tests register through `MonitorMachineRegistration`.
func monitorCoreSelfTest() {
    let (l, r) = selectPair((0..<40).map(Float.init), channels: 20, pair: 8)
    precondition(l == [16, 36] && r == [17, 37], "Octatrack MAIN channel selection failed")
    let (sl, sr) = selectPair([1, 2, 3, 4], channels: 2, pair: 0)
    precondition(sl == [1, 3] && sr == [2, 4], "Stereo selection failed")
    let (ml, mr) = selectPair([1, 2], channels: 1, pair: 0)
    precondition(ml == [1, 2] && mr == ml, "Mono selection failed")
    precondition(selectPair([1, 2], channels: 2, pair: 2).0.isEmpty)
    let multichannel = (0..<16).map(Float.init)
    for channel in 0..<8 {
        let (l, r) = selectPair(multichannel, channels: 8, pair: channel, mono: true)
        precondition(l == [Float(channel), Float(channel + 8)] && r == l, "8-channel mono routing failed")
    }
    for pair in 0..<4 {
        let (l, r) = selectPair(multichannel, channels: 8, pair: pair)
        precondition(l == [Float(pair * 2), Float(pair * 2 + 8)] && r == [Float(pair * 2 + 1), Float(pair * 2 + 9)], "8-channel stereo routing failed")
    }
    var incoming = TransportState()
    incoming.receive(0xFA, time: 1); precondition(incoming.playing == true && incoming.transportRevision == 1)
    for tick in 0...24 { incoming.receive(0xF8, time: 1 + Double(tick) / 48) }
    precondition(abs((incoming.bpm ?? 0) - 120) < 0.01 && incoming.transportRevision == 1)
    incoming.receive(0xFC, time: 2); precondition(incoming.playing == false)
    incoming.receive(0xFB, time: 3); precondition(incoming.playing == true)
    incoming.receive(0x90, time: 3); precondition(incoming.playing == true && incoming.transportRevision == 3)
    precondition(transportLights(playing: true) == (true, false) && transportLights(playing: false) == (false, true), "Play or Stop lit, never both")
    precondition(transportLights(playing: nil) == (false, false), "unknown transport: neither key lit")
    var shared = TransportState()
    shared.receive(0xFA, time: 4); shared.receive(0xFC, time: 5)
    precondition(transportLights(playing: shared.playing) == (false, true), "Stop after Play: Play goes dark")
    shared.receive(0xFB, time: 6)
    precondition(transportLights(playing: shared.playing) == (true, false), "Continue: Play lit, Stop dark")
    let packetMemory = UnsafeMutableRawPointer.allocate(byteCount: 2048, alignment: MemoryLayout<MIDIPacketList>.alignment)
    let list = packetMemory.bindMemory(to: MIDIPacketList.self, capacity: 1)
    var packet = MIDIPacketListInit(list)
    let sysex: [UInt8] = [0xF0] + Array(repeating: 0x01, count: 300) + [0xF7]
    sysex.withUnsafeBufferPointer { packet = MIDIPacketListAdd(list, 2048, packet, 0, $0.count, $0.baseAddress!) }
    let messages: [UInt8] = [0xFA, 0xFC, 0xFB]
    for byte in messages {
        var value = byte
        withUnsafePointer(to: &value) { packet = MIDIPacketListAdd(list, 2048, packet, 0, 1, $0) }
    }
    var decoded: [UInt8] = []
    consumeMIDIPackets(UnsafePointer(list)) { byte, _ in if [UInt8(0xFA), 0xFB, 0xFC].contains(byte) { decoded.append(byte) } }
    precondition(decoded == messages, "Variable-length MIDI packet decoding failed")
    packetMemory.deallocate()
    precondition(abs(clockTickNanos(bpm: 120) - 20_833_333.333) < 0.01, "24 PPQN interval at 120 BPM")
    let due = clockTicksDue(nextTick: 0, now: 0, horizon: 100_000_000, bpm: 120)
    precondition(due.ticks.count == 5 && due.ticks[1] == clockTickNanos(bpm: 120), "five ticks fit in a 100 ms lookahead at 120 BPM")
    precondition(abs(due.nextTick - 5 * clockTickNanos(bpm: 120)) < 0.01, "phase carries across batches")
    let carried = clockTicksDue(nextTick: due.nextTick, now: 100_000_000, horizon: 200_000_000, bpm: 120)
    precondition(carried.ticks.first == due.nextTick, "no tick is lost or doubled between batches")
    let faster = clockTicksDue(nextTick: due.nextTick, now: 100_000_000, horizon: 200_000_000, bpm: 240)
    precondition(faster.ticks.count == 10 && abs(faster.ticks[1] - faster.ticks[0] - clockTickNanos(bpm: 240)) < 0.01, "tempo change applies from the next batch")
    let resumed = clockTicksDue(nextTick: 0, now: 5_000_000_000, horizon: 5_100_000_000, bpm: 120)
    precondition(resumed.ticks.first == 5_000_000_000 && resumed.ticks.count == 5, "a stale phase resyncs instead of bursting missed ticks")
    precondition(clockTicksDue(nextTick: 50, now: 0, horizon: 40, bpm: 120).ticks.isEmpty, "nothing due before the horizon")
    let (mixL, mixR) = sumMonitorMix([1, 2, 3, 4, 5, 6], channels: 3, weights: [(0, 1, 0), (2, 0, 0.5)])
    precondition(mixL == [1,4] && mixR == [1.5,3], "Computer mixer coefficient routing failed")
    let (silent, _) = sumMonitorMix([1,2], channels: 2, weights: [])
    precondition(silent == [0], "Computer mixer mute failed")
    var parser = MIDIControlParser()
    let stream: [UInt8] = [0xF8, 0xB2, 94, 127, 0xF8, 94, 0, 0xF0, 1, 94, 0xF7, 94, 5, 0x90, 60, 100, 0xB0, 95, 10]
    var controls: [[UInt8]] = []
    for byte in stream { if let event = parser.receive(byte) { controls.append([event.channel, event.controller, event.value]) } }
    precondition(controls == [[2, 94, 127], [2, 94, 0], [0, 95, 10]], "CC parser: running status, clock and SysEx bytes")
    print("PASS: isolated Computer mix, stereo routing and mute")
    print("PASS: multi-packet MIDI transport after long SysEx; Play = Start only; no hardware messages sent")
    print("PASS: incoming MIDI Start/Continue/Stop, Play/Stop lit from one transport state, device-owned 120 BPM clock")
    print("PASS: continuous 24 PPQN clock scheduling: phase, tempo change, resync")
    let firstTap = tapTempo(taps: [], now: 10)
    precondition(firstTap.bpm == nil && firstTap.taps == [10], "one tap sets nothing")
    precondition(tapTempo(taps: [0, 0.5, 1.0], now: 1.5).bpm == 120, "taps every 0.5 s = 120 BPM")
    precondition(tapTempo(taps: [0], now: 3).bpm == nil, "a pause over 2 s starts again")
    precondition(tapTempo(taps: [0, 1, 2, 3, 4, 5], now: 6).taps.count == 5, "only the last five taps count")
    precondition(tapTempo(taps: [0], now: 0.05).bpm == MIDIClockGenerator.tempoRange.upperBound, "clamped to the clock range")
    print("PASS: Tap Tempo: averages the last taps, restarts after 2 s, clamped")
    print(playbackMarkSelfTest())
    print(hardwareKeySelfTest())
}
