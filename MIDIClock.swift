import CoreAudio
import CoreMIDI
import Foundation

/// Nanoseconds between two MIDI Timing Clock bytes at `bpm` (24 PPQN).
func clockTickNanos(bpm: Double) -> Double { 60_000_000_000 / (bpm * MIDIClockGenerator.ticksPerBeat) }

/// Pure scheduling step: every tick due before `horizon` is returned, and the phase is carried
/// in the returned next-tick time so tempo changes never shift ticks that are already queued.
/// A phase older than `resyncAfter` (process was suspended, cable unplugged for long) restarts
/// at `now` instead of bursting the missed ticks into the machine.
func clockTicksDue(nextTick: Double, now: Double, horizon: Double, bpm: Double, resyncAfter: Double = 250_000_000) -> (ticks: [Double], nextTick: Double) {
    var next = nextTick < now - resyncAfter ? now : nextTick
    let interval = clockTickNanos(bpm: bpm)
    var due: [Double] = []
    while next < horizon { due.append(next); next += interval }
    return (due, next)
}

/// Keeps one clock generator per MIDI destination inside this process, so two instrument rows
/// (or two windows) can never feed the same machine two clocks.
final class MIDIClockRegistry {
    static let shared = MIDIClockRegistry()
    private let lock = NSLock()
    private var owners: [MIDIUniqueID: ObjectIdentifier] = [:]
    /// Returns false when another generator already clocks `destination`.
    func claim(_ destination: MIDIEndpointRef, by owner: AnyObject) -> Bool {
        guard let id = MIDIClockRegistry.uniqueID(destination) else { return false }
        lock.lock(); defer { lock.unlock() }
        if let current = owners[id], current != ObjectIdentifier(owner) { return false }
        owners[id] = ObjectIdentifier(owner); return true
    }
    func release(_ destination: MIDIEndpointRef, by owner: AnyObject) {
        guard let id = MIDIClockRegistry.uniqueID(destination) else { return }
        lock.lock(); defer { lock.unlock() }
        if owners[id] == ObjectIdentifier(owner) { owners[id] = nil }
    }
    static func uniqueID(_ endpoint: MIDIEndpointRef) -> MIDIUniqueID? {
        guard endpoint != 0 else { return nil }
        var id: MIDIUniqueID = 0
        return MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id) == noErr ? id : nil
    }
}

/// Continuous 24 PPQN MIDI clock for one destination. Ticks are stamped with CoreMIDI host times
/// about 100 ms ahead and handed to the MIDI server, which owns the final timing; this process
/// only has to wake every 40 ms on a user-interactive thread. Transport (Start/Stop/Continue)
/// is sent elsewhere and never pauses the clock. Losing the destination holds the ticks and
/// keeps the phase; a destination that comes back is clocked again on the next wake-up.
final class MIDIClockGenerator {
    static let ticksPerBeat = 24.0
    static let tempoRange = 20.0...300.0
    private static let lookaheadNanos = 100_000_000.0
    private static let wakeNanos: UInt64 = 40_000_000
    private let port: MIDIPortRef
    private let lock = NSLock()
    private var destination = MIDIEndpointRef()
    private var tempo = 120.0
    private var running = false
    private var thread: Thread?
    private var sendFailed = false
    private var ticksSent: UInt64 = 0

    init(port: MIDIPortRef) { self.port = port }
    deinit { stop() }

    var bpm: Double {
        get { lock.lock(); defer { lock.unlock() }; return tempo }
        set { lock.lock(); tempo = min(max(newValue, Self.tempoRange.lowerBound), Self.tempoRange.upperBound); lock.unlock() }
    }
    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    /// (ticks sent since start, whether the last MIDISend to a present destination failed)
    var health: (ticks: UInt64, failed: Bool) { lock.lock(); defer { lock.unlock() }; return (ticksSent, sendFailed) }

    /// Points the clock at a (possibly new or absent) destination. Returns false if another
    /// generator in this process already clocks it; the clock then holds its ticks.
    @discardableResult func setDestination(_ endpoint: MIDIEndpointRef) -> Bool {
        lock.lock(); let previous = destination; lock.unlock()
        if previous == endpoint { return true }
        if previous != 0 { MIDIClockRegistry.shared.release(previous, by: self) }
        let owned = endpoint == 0 || MIDIClockRegistry.shared.claim(endpoint, by: self)
        lock.lock(); destination = owned ? endpoint : 0; sendFailed = false; lock.unlock()
        return owned
    }

    func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true; ticksSent = 0; sendFailed = false
        lock.unlock()
        let worker = Thread { [weak self] in self?.run() }
        worker.name = "MIDI clock"
        worker.qualityOfService = .userInteractive
        worker.threadPriority = 1
        thread = worker
        worker.start()
    }

    func stop() {
        lock.lock(); running = false; lock.unlock()
        thread = nil
    }

    private func run() {
        let packetBytes = 2048
        let memory = UnsafeMutableRawPointer.allocate(byteCount: packetBytes, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { memory.deallocate() }
        let list = memory.bindMemory(to: MIDIPacketList.self, capacity: 1)
        var tick: UInt8 = 0xF8
        var nextTick = Double(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()))
        while true {
            lock.lock()
            let active = running, target = destination, bpm = tempo
            lock.unlock()
            guard active else { return }
            let now = Double(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()))
            let schedule = clockTicksDue(nextTick: nextTick, now: now, horizon: now + Self.lookaheadNanos, bpm: bpm)
            nextTick = schedule.nextTick
            if target != 0, !schedule.ticks.isEmpty {
                var packet = MIDIPacketListInit(list)
                for time in schedule.ticks {
                    packet = MIDIPacketListAdd(list, packetBytes, packet, AudioConvertNanosToHostTime(UInt64(time)), 1, &tick)
                }
                let result = MIDISend(port, target, list)
                lock.lock()
                sendFailed = result != noErr
                if result == noErr { ticksSent += UInt64(schedule.ticks.count) }
                lock.unlock()
            }
            mach_wait_until(AudioConvertNanosToHostTime(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()) + Self.wakeNanos))
        }
    }
}

/// Tap tempo: the taps that still count, and the tempo they give.
/// - Parameters:
///   - taps: earlier tap times in seconds, oldest first.
///   - now: time of the new tap.
/// - Returns: the taps to keep (a pause over 2 s starts a fresh count, at most 5 taps are kept) and the averaged,
///   clamped BPM once there are two taps; nil BPM after a single tap.
func tapTempo(taps: [TimeInterval], now: TimeInterval) -> (taps: [TimeInterval], bpm: Double?) {
    let continuing = taps.last.map { now > $0 && now - $0 <= 2 } ?? false
    let kept = Array((continuing ? taps : []).suffix(4)) + [now]
    guard let first = kept.first, kept.count > 1 else { return (kept, nil) }
    let beat = (now - first) / Double(kept.count - 1)
    let bpm = min(max(60 / beat, MIDIClockGenerator.tempoRange.lowerBound), MIDIClockGenerator.tempoRange.upperBound)
    return (kept, (bpm * 10).rounded() / 10)
}

/// Collects one complete sysex message (F0 … F7) at a time from a MIDI byte stream; real-time bytes pass through it.
struct SysExAssembler {
    private var buffer: [UInt8] = []
    let limit: Int
    init(limit: Int = 40000) { self.limit = limit }
    /// - Returns: the finished message when `byte` is its F7.
    mutating func receive(_ byte: UInt8) -> [UInt8]? {
        if byte >= 0xF8 { return nil }
        if byte == 0xF0 { buffer = [byte]; return nil }
        guard !buffer.isEmpty else { return nil }
        buffer.append(byte)
        if byte == 0xF7 { defer { buffer.removeAll() }; return buffer }
        if buffer.count > limit { buffer.removeAll() }
        return nil
    }
}

/// Sends raw MIDI bytes (one message or a whole sysex) to one destination.
@discardableResult func sendMIDIBytes(_ bytes: [UInt8], port: MIDIPortRef, to destination: MIDIEndpointRef) -> Bool {
    // Inside a plug-in the host's MIDI out mirrors channel-voice messages, and carries them alone while the USB port is absent.
    let mirrored = MonitorHost.midiOut.map { tap -> Bool in
        guard let status = bytes.first, status < 0xF0 else { return false }
        tap(bytes); return true
    } ?? false
    guard destination != 0, !bytes.isEmpty else { return mirrored }
    let size = bytes.count + 1024
    let allocation = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
    defer { allocation.deallocate() }
    let list = allocation.bindMemory(to: MIDIPacketList.self, capacity: 1)
    let first = MIDIPacketListInit(list)
    return bytes.withUnsafeBufferPointer { data in
        MIDIPacketListAdd(list, size, first, 0, bytes.count, data.baseAddress!)
        return MIDISend(port, destination, list) == noErr
    }
}
