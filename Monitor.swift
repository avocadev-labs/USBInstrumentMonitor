import Cocoa
import AVFoundation
import CoreMedia
import AudioToolbox
import CoreMIDI
import CoreAudio

// Capture all USB channels and explicitly select one stereo pair.
func selectPair(_ samples: [Float], channels: Int, pair: Int, mono: Bool = false) -> ([Float], [Float]) {
    let left = mono ? pair : pair * 2
    guard channels > 0, pair >= 0, left < channels else { return ([], []) }
    let right = mono ? left : min(left + 1, channels - 1)
    let frames = samples.count / channels
    return ((0..<frames).map { samples[$0 * channels + left] },
            (0..<frames).map { samples[$0 * channels + right] })
}

struct ChannelChoice {
    let name: String
    let index: Int
    let mono: Bool
    /// Octatrack pair (0–9) this choice belongs to; nil on other machines.
    var pair: Int? = nil
}
/// Row name for an Octatrack pair in the octabam 20-channel layout (tracks 1–8, Main, Cue); plain numbers otherwise.
func octaPairLabel(_ pair: Int, count: Int, track8Master: Bool, cueStudio: Bool) -> String {
    guard count == 20 else { return "Pair \(pair + 1)" }
    switch pair {
    case 7: return track8Master ? "Master" : "T8"
    case 8: return "Main"
    case 9: return cueStudio ? "Cue S" : "Cue"
    default: return "T\(pair + 1)"
    }
}
/// The Octatrack offers every pair three ways (stereo, left mono, right mono) and ignores `mono`;
/// on the other machines `mono` selects single channels instead of pairs.
func channelChoices(device: String, count: Int, mono: Bool, track8Master: Bool = false, cueStudio: Bool = false) -> [ChannelChoice] {
    guard count > 0 else { return [] }
    if device == "rytm" {
        if count == 2 { return [ChannelChoice(name: "Main Out", index: 0, mono: false)] }
        if count == 10 || count == 12 {
            let voices = ["BD", "SD", "RS/CP", "BT", "LT", "MT/HT", "CH/OH", "CY/CB"]
            var choices = [ChannelChoice(name: "Main Out", index: 0, mono: false)]
            choices += voices.enumerated().map { ChannelChoice(name: $0.element, index: $0.offset + 2, mono: true) }
            if count == 12 {
                choices.append(ChannelChoice(name: "Input L", index: 10, mono: true))
                choices.append(ChannelChoice(name: "Input R", index: 11, mono: true))
            }
            return choices
        }
        return (0..<count).map { ChannelChoice(name: "Mono \($0 + 1)", index: $0, mono: true) }
    }
    if device == "octa", count >= 2 {
        // Pairs are fixed at 1–2, 3–4, …: a pair is monitored as stereo or as one of its two monos, never 2–3.
        return (0..<(count / 2)).flatMap { pair -> [ChannelChoice] in
            let label = octaPairLabel(pair, count: count, track8Master: track8Master, cueStudio: cueStudio)
            let first = pair * 2 + 1
            return [ChannelChoice(name: "\(label) · \(first)–\(first + 1)", index: pair, mono: false, pair: pair),
                    ChannelChoice(name: "\(label) L · \(first)", index: pair * 2, mono: true, pair: pair),
                    ChannelChoice(name: "\(label) R · \(first + 1)", index: pair * 2 + 1, mono: true, pair: pair)]
        }
    }
    return (0..<(mono ? count : (count + 1) / 2)).map { index in
        let start = mono ? index + 1 : index * 2 + 1
        let name = mono ? "Mono \(start)" : (device == "rytm" && count == 2 ? "USB Mix · 1–2" : "\(start)–\(min(start + 1, count))")
        return ChannelChoice(name: name, index: index, mono: mono)
    }
}

/// USB channels an Octatrack key covers: a mono key its own channel, a pair key both of its channels.
/// - Parameter choice: an Octatrack pair or mono choice.
/// - Returns: zero-based USB channels.
func octaChannels(_ choice: ChannelChoice) -> Set<Int> {
    choice.mono ? [choice.index] : [choice.index * 2, choice.index * 2 + 1]
}

/// USB channels the Octatrack monitor is playing: the Shift-picked set, or the channels of the single selected choice.
/// - Parameters:
///   - single: the single selected choice, when there is no multi-selection.
///   - channels: the Shift-picked mono channels, or nil while a single choice is selected.
/// - Returns: zero-based USB channels (empty = silence).
func octaMonitoredChannels(single: ChannelChoice?, channels: Set<Int>?) -> Set<Int> {
    channels ?? single.map(octaChannels) ?? []
}

/// One track's state, shared by its square key, its label and its routing-row label: audio red wins, then MIDI yellow,
/// then green (audio in the USB stream or MIDI port present) or grey. Main / Cue pass `midiSelected` false: audio only.
/// - Parameters:
///   - pair: zero-based Octatrack pair (0–7 tracks, 8 Main, 9 Cue).
///   - monitored: channels from `octaMonitoredChannels`; L, R or both make the track red.
///   - assigned: the track has an audio or MIDI assignment.
///   - midiSelected: the matching MIDI track (M1–M8) is selected.
func octaTrackLight(pair: Int, monitored: Set<Int>, assigned: Bool, midiSelected: Bool) -> OctaChannelLight {
    if !monitored.isDisjoint(with: [pair * 2, pair * 2 + 1]) { return .audio }
    if midiSelected { return .midi }
    return assigned ? .ready : .unassigned
}

/// Shift-click on an Octatrack key: flips that mono channel, or both channels of a pair, in the multi-selection.
/// - Parameters:
///   - current: mono channels already multi-selected, or nil while a single choice is selected.
///   - single: the single selected choice, which seeds the set with the channels it covers.
///   - choice: the shift-clicked pair or mono channel.
/// - Returns: the new set of selected mono channels (may be empty).
func toggleOctaMono(current: Set<Int>?, single: ChannelChoice?, choice: ChannelChoice) -> Set<Int> {
    var channels = current ?? single.map(octaChannels) ?? []
    let keys = octaChannels(choice)
    if keys.isSubset(of: channels) { channels.subtract(keys) } else { channels.formUnion(keys) }
    return channels
}

/// Monitor weights for several Octatrack mono channels: each one is its own signal, centred in both speakers,
/// so channels 1 + 2 are heard as two mono sources and never as the 1–2 stereo pair.
/// - Parameter channels: zero-based USB channels to play.
/// - Returns: (channel, left gain, right gain) for `sumMonitorMix`.
func octaMonoMix(_ channels: Set<Int>) -> [(Int, Float, Float)] {
    channels.sorted().map { ($0, 1, 1) }
}

/// Plain click on an Octatrack key: a lit key turns off (if it was the only one, nothing plays), an unlit key becomes the only selection.
/// - Parameters:
///   - choice: the clicked pair or mono channel.
///   - single: the single selected choice, when there is no multi-selection.
///   - channels: the Shift-picked mono channels, or nil while a single choice is selected.
/// - Returns: the mono channels left after turning the key off (empty = silence), or nil to select `choice` alone.
func octaClickToggling(_ choice: ChannelChoice, single: ChannelChoice?, channels: Set<Int>?) -> Set<Int>? {
    if let channels = channels {
        let keys = octaChannels(choice)
        return keys.isSubset(of: channels) ? channels.subtracting(keys) : nil
    }
    guard let single = single, single.index == choice.index, single.mono == choice.mono else { return nil }
    return []
}

// Monochrome menu-bar marks: the Deluge's own pixel logo (DelugeLogo) and the round AR / OT knob badges.
func brandImage(machine: String) -> NSImage {
    guard let letters = MachineBadge.letters(for: machine) else { return delugeLogoImage() }
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        NSColor.labelColor.setFill()
        MachineBadge.path(letters, topLeft: NSPoint(x: 0.5, y: 17.5), scale: 17 / MachineBadge.bounds.width).fill()
        return true
    }
    image.isTemplate = true
    return image
}
func waveformImage(_ envelope: [(Float, Float)]) -> NSImage {
    let image = NSImage(size: NSSize(width: 26, height: 18), flipped: false) { _ in
        NSColor.labelColor.setStroke()
        let path = NSBezierPath(); path.lineWidth = 1; path.lineCapStyle = .round
        path.move(to: NSPoint(x: 1, y: 9)); path.line(to: NSPoint(x: 25, y: 9))
        for (index, bounds) in envelope.suffix(24).enumerated() {
            let low = CGFloat(min(1, sqrt(abs(bounds.0)))) * 7.5
            let high = CGFloat(min(1, sqrt(abs(bounds.1)))) * 7.5
            let x = CGFloat(index) + 1
            path.move(to: NSPoint(x: x, y: 9 - low)); path.line(to: NSPoint(x: x, y: 9 + high))
        }
        path.stroke(); return true
    }
    image.isTemplate = true
    return image
}
/// The envelope at the resolution `waveformImage` can show (half-point bar heights), so equal bars mean an equal image.
func waveformBars(_ envelope: [(Float, Float)]) -> [Int] {
    envelope.suffix(24).flatMap { [Int((min(1, sqrt(abs($0.0))) * 15).rounded()), Int((min(1, sqrt(abs($0.1))) * 15).rounded())] }
}
/// Everything a menu-bar mark shows. The 20 Hz loop rebuilds the image and tooltips only when this changes:
/// replacing a status-item image makes WindowServer redraw the menu bar, which cost ~30 % CPU while idle.
struct PlaybackMarkState: Equatable {
    var bars: [Int]?    // nil = idle logo
    var dot: SidecarDot
    var sidecarNote: String
}
/// Self-test for the menu-bar mark change detection.
func playbackMarkSelfTest() -> String {
    let silent = Array(repeating: (Float(0), Float(0)), count: 24)
    precondition(waveformBars(silent) == waveformBars(silent), "silence is stable")
    precondition(waveformBars(silent).count == 48)
    var hit = silent; hit[23] = (-0.5, 0.5)
    precondition(waveformBars(hit) != waveformBars(silent), "a hit changes the mark")
    var tiny = silent; tiny[23] = (0, 0.0001)
    precondition(waveformBars(tiny) == waveformBars(silent), "sub-pixel noise does not redraw")
    let idle = PlaybackMarkState(bars: nil, dot: .none, sidecarNote: "")
    precondition(idle == PlaybackMarkState(bars: nil, dot: .none, sidecarNote: ""))
    precondition(idle != PlaybackMarkState(bars: nil, dot: .ok, sidecarNote: ""), "a Sidecar dot change redraws")
    return "PASS: menu-bar mark redraws only when its waveform, dot or tooltip changes"
}

final class AudioLane: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let output = AVCaptureAudioDataOutput()
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let queue = DispatchQueue(label: UUID().uuidString)
    let lock = NSLock()
    var customMix: [(Int, Float, Float)]?
    var inputPeaks: [Float] = []
    var envelope: [(Float, Float)] = Array(repeating: (0, 0), count: 24)
    var lastAudioTime: TimeInterval = 0
    var pending = 0
    var active = false
    var pair = 0
    var mono = false
    var gain: Float = 0.5
    var format: AVAudioFormat!
    var errorHandler: ((String) -> Void)?
    var didReportError = false

    func start(device: AVCaptureDevice, pair: Int, mono: Bool = false) throws {
        self.pair = pair; self.mono = mono
        guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(device.activeFormat.formatDescription) else {
            throw NSError(domain: "Monitor", code: 1, userInfo: [NSLocalizedDescriptionKey: "The device has no audio format."])
        }
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: asbd.pointee.mSampleRate, channels: 2) else {
            throw NSError(domain: "Monitor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unsupported sample rate."])
        }
        format = stereo
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw NSError(domain: "Monitor", code: 3, userInfo: [NSLocalizedDescriptionKey: "Cannot open this USB audio device."])
        }
        session.addInput(input)
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: stereo.sampleRate]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        session.commitConfiguration()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: stereo)
        player.volume = gain
        do { try engine.start() } catch { stop(); throw error }
        lock.lock(); active = true; lock.unlock()
        player.play()
        session.startRunning()
    }
    func stop() {
        lock.lock(); active = false; lock.unlock()
        session.stopRunning()
        queue.sync {} // Drain capture callbacks before stopping the player.
        output.setSampleBufferDelegate(nil, queue: nil)
        player.stop(); engine.stop()
    }
    func visualEnvelope() -> [(Float, Float)] {
        lock.lock(); defer { lock.unlock() }
        return Date.timeIntervalSinceReferenceDate - lastAudioTime < 0.25 ? envelope : Array(repeating: (0, 0), count: 24)
    }
    /// Capture buffers arrived in the last 0.3 s.
    var isStreaming: Bool { lock.lock(); defer { lock.unlock() }; return Date.timeIntervalSinceReferenceDate - lastAudioTime < 0.3 }
    func setCustomMix(_ value: [(Int, Float, Float)]?) { lock.lock(); customMix = value; lock.unlock() }
    func meterPeaks() -> [Float] { lock.lock(); defer { lock.unlock() }; return Date.timeIntervalSinceReferenceDate - lastAudioTime < 0.3 ? inputPeaks : inputPeaks.map { _ in 0 } }
    func setPair(_ value: Int, mono: Bool = false) { lock.lock(); pair = value; self.mono = mono; lock.unlock() }
    func setGain(_ value: Float) { gain = value; player.volume = value }
    func report(_ message: String) {
        guard !didReportError else { return }; didReportError = true
        DispatchQueue.main.async { self.errorHandler?(message) }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); let canPlay = active && pending < 8; let selectedPair = pair; let selectedMono = mono; let weights = customMix; lock.unlock()
        guard canPlay else { return }
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let ptr = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let asbd = ptr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mBitsPerChannel == 32,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              abs(asbd.mSampleRate - format.sampleRate) < 1 else {
            report("Unsupported capture format. Stop and try a different device format in Audio MIDI Setup."); return
        }
        let channels = Int(asbd.mChannelsPerFrame)
        guard (selectedMono ? selectedPair : selectedPair * 2) < channels else { report("Selected channel is unavailable. Stop and refresh devices."); return }
        let bytes = CMBlockBufferGetDataLength(block)
        guard bytes > 0, bytes % MemoryLayout<Float>.size == 0 else { return }
        var samples = [Float](repeating: 0, count: bytes / MemoryLayout<Float>.size)
        let result = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
        guard result == kCMBlockBufferNoErr else { return }
        var peaks = [Float](repeating: 0, count: channels)
        for (index, value) in samples.enumerated() { peaks[index % channels] = max(peaks[index % channels], abs(value)) }
        lock.lock(); inputPeaks = peaks; lock.unlock()
        let left: [Float], right: [Float]
        if let weights = weights { (left, right) = sumMonitorMix(samples, channels: channels, weights: weights) }
        else { (left, right) = selectPair(samples, channels: channels, pair: selectedPair, mono: selectedMono) }
        guard !left.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)),
              let data = buffer.floatChannelData else { return }
        let low = min(left.min() ?? 0, right.min() ?? 0, 0)
        let high = max(left.max() ?? 0, right.max() ?? 0, 0)
        lock.lock()
        envelope.append((low, high)); envelope.removeFirst(envelope.count - 24)
        lastAudioTime = Date.timeIntervalSinceReferenceDate
        lock.unlock()
        buffer.frameLength = AVAudioFrameCount(left.count)
        left.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: left.count) }
        right.withUnsafeBufferPointer { data[1].update(from: $0.baseAddress!, count: right.count) }
        lock.lock(); pending += 1; lock.unlock()
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self = self else { return }
            self.lock.lock(); self.pending -= 1; self.lock.unlock()
        }
    }
}

func consumeMIDIPackets(_ list: UnsafePointer<MIDIPacketList>, apply: (UInt8, Double) -> Void) {
    let packetOffset = MemoryLayout<MIDIPacketList>.offset(of: \.packet)!
    let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \.data)!
    var packet = UnsafeRawPointer(list).advanced(by: packetOffset).assumingMemoryBound(to: MIDIPacket.self)
    for _ in 0..<list.pointee.numPackets {
        let time = packet.pointee.timeStamp == 0 ? ProcessInfo.processInfo.systemUptime : Double(packet.pointee.timeStamp) / AudioGetHostClockFrequency()
        let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(packet).advanced(by: dataOffset), count: Int(packet.pointee.length))
        for byte in bytes { apply(byte, time) }
        packet = UnsafePointer(MIDIPacketNext(packet))
    }
}

struct TransportState {
    var playing: Bool? = nil
    /// Stopped by a pause from the panel (Rytm PLAY while playing); Continue resumes. Any received Start / Continue / Stop clears it.
    var paused = false
    var sent = false
    var transportRevision = 0
    var bpm: Double? = nil
    var lastTick: Double? = nil
    var beatStart: Double? = nil
    var ticks = 0
    mutating func receive(_ byte: UInt8, time: Double) {
        switch byte {
        case 0xFA, 0xFB: playing = true; paused = false; sent = false; transportRevision += 1
        case 0xFC: playing = false; paused = false; sent = false; transportRevision += 1
        case 0xF8:
            if let last = lastTick, time - last > 1 { beatStart = nil; ticks = 0; bpm = nil }
            lastTick = time
            if let start = beatStart {
                ticks += 1
                if ticks >= 24 {
                    let seconds = time - start
                    let measured = 60 / max(seconds, 0.001)
                    if measured >= 20 && measured <= 400 { bpm = measured }
                    beatStart = time; ticks = 0
                }
            } else { beatStart = time; ticks = 0 }
        default: break
        }
    }
}

/// Transport keys lit from the one machine transport state, never from the last key clicked: Play (also after Continue)
/// while playing, Stop while stopped, neither while the state is unknown.
/// - Parameter playing: `TransportState.playing`, updated by sent and received Start / Continue / Stop.
/// - Returns: whether the Play and the Stop key are lit; never both.
func transportLights(playing: Bool?) -> (play: Bool, stop: Bool) {
    (playing == true, playing == false)
}

final class MachineTransport {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var input = MIDIPortRef()
    private var source = MIDIEndpointRef()
    private var destination = MIDIEndpointRef()
    private let lock = NSLock()
    private var state = TransportState()
    private var instrument = ""
    private var lastRefresh: TimeInterval = 0
    private var clock: MIDIClockGenerator?
    /// True when another generator in this process already clocks the destination.
    private(set) var clockConflict = false
    /// Endpoint lookup that replaces the name match (the Octatrack's PORT choice); nil = match `instrument` by name.
    private let endpoints: (source: () -> MIDIEndpointRef, destination: () -> MIDIEndpointRef)?
    init(instrument: String, endpoints: (source: () -> MIDIEndpointRef, destination: () -> MIDIEndpointRef)? = nil) {
        self.instrument = instrument
        self.endpoints = endpoints
        guard MIDIClientCreateWithBlock("USB Instrument Monitor \(instrument)" as CFString, &client, { [weak self] _ in
            self?.refresh(force: true)
        }) == noErr else { return }
        _ = MIDIOutputPortCreate(client, "Transport" as CFString, &port)
        _ = MIDIInputPortCreateWithBlock(client, "Machine state" as CFString, &input) { [weak self] list, _ in
            self?.receive(list)
        }
        if port != 0 { clock = MIDIClockGenerator(port: port) }
        if endpoints != nil {
            NotificationCenter.default.addObserver(forName: OctaMIDIPortChoice.changed, object: nil, queue: nil) { [weak self] _ in
                self?.refresh(force: true)
            }
        }
        refresh(force: true)
    }
    deinit {
        NotificationCenter.default.removeObserver(self)
        clock?.stop()
        if source != 0 { MIDIPortDisconnectSource(input, source) }
        if input != 0 { MIDIPortDispose(input) }
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
    }
    private func name(_ endpoint: MIDIEndpointRef) -> String {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &value) == noErr,
              let string = value?.takeRetainedValue() else { return "" }
        return (string as String).lowercased()
    }
    func refresh(force: Bool = false) {
        let now = Date.timeIntervalSinceReferenceDate
        guard force || now - lastRefresh > 2 else { return }; lastRefresh = now
        let newSource = endpoints?.source()
            ?? (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first { name($0).contains(instrument) } ?? 0
        destination = endpoints?.destination()
            ?? (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first { name($0).contains(instrument) } ?? 0
        clockConflict = clock?.setDestination(destination) == false
        if source != newSource {
            if source != 0 { MIDIPortDisconnectSource(input, source) }
            source = newSource
            lock.lock(); state = TransportState(); lock.unlock()
            if source != 0, input != 0, MIDIPortConnectSource(input, source, nil) != noErr { source = 0 }
        }
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        lock.lock(); defer { lock.unlock() }
        consumeMIDIPackets(list) { byte, time in state.receive(byte, time: time) }
    }
    func snapshot() -> (TransportState, Bool, Bool) {
        refresh()
        lock.lock(); var copy = state; lock.unlock()
        if let last = copy.lastTick, ProcessInfo.processInfo.systemUptime - last > 2 { copy.bpm = nil }
        return (copy, source != 0, destination != 0)
    }
    @discardableResult func command(_ byte: UInt8) -> Bool { commands([byte]) }
    @discardableResult func play() -> Bool { commands([0xFA]) }
    @discardableResult func resume() -> Bool { commands([0xFB]) }
    @discardableResult func stop() -> Bool { commands([0xFC]) }
    /// Pause = Stop on the wire; the state remembers it so the next Play sends Continue.
    @discardableResult func pause() -> Bool { commands([0xFC], pausing: true) }

    // Clock: independent of transport. Start/Stop/Continue never touch it.
    var clockRunning: Bool { clock?.isRunning ?? false }
    var clockBPM: Double {
        get { clock?.bpm ?? 120 }
        set { clock?.bpm = newValue }
    }
    var clockHealth: (ticks: UInt64, failed: Bool) { clock?.health ?? (0, false) }
    func setClock(on: Bool) { on ? clock?.start() : clock?.stop() }
    private func commands(_ bytes: [UInt8], pausing: Bool = false) -> Bool {
        guard !bytes.isEmpty, bytes.allSatisfy({ [UInt8(0xFA), 0xFB, 0xFC].contains($0) }) else { return false }
        refresh(force: true)
        guard destination != 0, port != 0 else { return false }
        var list = MIDIPacketList()
        let success = withUnsafeMutablePointer(to: &list) { pointer in
            let first = MIDIPacketListInit(pointer)
            return bytes.withUnsafeBufferPointer { data in
                _ = MIDIPacketListAdd(pointer, MemoryLayout<MIDIPacketList>.size, first, 0, data.count, data.baseAddress!)
                return MIDISend(port, destination, pointer) == noErr
            }
        }
        if success { lock.lock(); state.playing = bytes.last != 0xFC; state.paused = pausing; state.sent = true; lock.unlock() }
        return success
    }
}

func sumMonitorMix(_ samples: [Float], channels: Int, weights: [(Int, Float, Float)]) -> ([Float], [Float]) {
    guard channels > 0 else { return ([], []) }
    let frames = samples.count / channels
    var left = [Float](repeating: 0, count: frames), right = left
    for (channel, l, r) in weights where channel >= 0 && channel < channels {
        for frame in 0..<frames { let value = samples[frame * channels + channel]; left[frame] += value * l; right[frame] += value * r }
    }
    return (left, right)
}

final class LaneControls: NSObject {
    let preferred: String
    /// Rytm only: the MIXER view, made on first use and kept so its mix survives view switches.
    var mixer: RytmMixerPanel?
    /// Rytm only: shared sysex/CC link that keeps the machine's mute state current for the buttons and the mixer.
    var rytmLink: RytmMixerLink?
    weak var container: NSView?
    var sizeChanged: ((NSSize) -> Void)?
    let titleLabel = NSTextField(labelWithString: "")
    let channelLabel = NSTextField(labelWithString: "Channels")
    let track8Label = NSTextField(labelWithString: "Track 8")
    let cueLabel = NSTextField(labelWithString: "Cue")
    let startMachine = NSButton(checkboxWithTitle: "Auto CUE", target: nil, action: nil)
    var transport: MachineTransport?
    let transportStatus = NSTextField(wrappingLabelWithString: "Machine: waiting for MIDI")
    let clockToggle = NSButton(checkboxWithTitle: "Clock out", target: nil, action: nil)
    let bpmField = NSTextField(string: "120")
    let bpmStepper = NSStepper()
    let bpmLabel = NSTextField(labelWithString: "BPM")
    /// Hardware panels only (Octatrack, Rytm): sets the clock BPM from the last few taps.
    let tapTempoKey = NSButton(title: "Tap Tempo", target: nil, action: nil)
    var tapTimes: [TimeInterval] = []
    let transportPlay = NSButton(title: "▶ Play", target: nil, action: nil)
    let transportContinue = NSButton(title: "Continue", target: nil, action: nil)
    let transportStop = NSButton(title: "■ Stop", target: nil, action: nil)
    /// Rytm only: RECORD key and the record mode it mirrors (RytmTransport.swift).
    let transportRecord = NSButton(title: "Record", target: nil, action: nil)
    var rytmRecord = RytmRecordMode.off

    var selectedDevice: AVCaptureDevice?
    /// Octatrack only: the OctaBAM USB audio interface CoreAudio publishes; nil = AUDIO tab disabled.
    var octaBAM: CoreAudioDeviceInfo?
    let playbackMark = NSButton()
    let channelGrid = NSView()
    var channelButtons: [NSButton] = []
    var rytmPads: [RytmPad] = []
    var channelNames: [String] = []
    var delugeLink: DelugeSongLink?
    /// Deluge-only views and the last song report.
    var delugeChrome: DelugeChrome?
    /// KIT section and SYNTH page; both play the clip selected on the Deluge via MIDI Follow.
    var delugeKit: DelugeKitSection?
    var delugeSynth: DelugeSynthPage?
    var delugeParams: DelugeParamsWindowController?
    var delugePreset: DelugePresetWindowController?
    var delugeCommands: DelugeCommandsSection?
    var choices: [ChannelChoice] = []
    var selectedPair = 0
    var mono = false
    /// Octatrack rows: one label and three keys (pair · L · R) per channel pair; a key's tag is its choice index.
    var pairLabels: [NSTextField] = []
    var octaKeys: [NSButton] = []
    var octaModeKeys: [NSButton] = []
    let octaBackground = OctaPanelView()
    let octaSubtitle = NSTextField(labelWithString: "OCTABAM")
    /// Refresh, Quit and the output note, owned by `Monitor` and placed by the hardware-panel layout (Octatrack, Rytm).
    var hardwareFooter: [NSView] = []
    /// Octatrack: app-wide key monitor for Space = Play / Stop while the pointer is over the panel.
    var spaceKeyMonitor: Any?
    let rytmMonitorLabel = NSTextField(labelWithString: "MONITOR")
    let volumeLabel = NSTextField(labelWithString: "Volume")
    /// Index into `choices` for the Octatrack, remembered across unplugs; Main Out stereo until the user picks.
    var savedOctaChoice: Int { monitorDefaults.object(forKey: "octaChoice") as? Int ?? 24 }
    /// Octatrack mono channels picked with Shift-click, each played as its own signal; nil = the single `selectedPair` plays.
    var octaMonoChannels: Set<Int>? = (monitorDefaults.array(forKey: "octaMonoChannels") as? [Int]).map(Set.init) {
        didSet { monitorDefaults.set(octaMonoChannels.map { $0.sorted() }, forKey: "octaMonoChannels") }
    }
    /// Octatrack MIDI output port present: MIDI track keys are green when it is, grey when not.
    var octaMIDIConnected = false
    /// Octatrack MIDI tracks 1–8 (zero-based) selected on the M1–M8 keys; display only, unrelated to USB audio channels and MIDI channel numbers.
    var octaMIDIKeys: [NSButton] = []
    /// Square T1–T8 track keys (tag = the track's pair choice); state comes from `updateOctaPairLabels`.
    var octaTrackKeys: [NSButton] = []
    /// Rytm only: the open internal view (PADS / RECORDER / MIXER), its header keys and the RECORDER view (made on first use).
    var rytmView = RytmView.pads
    /// PADS view PLAY | MUTE | CHRO | SCNE | PERF mode and the SCNE / PERF inspector (RytmMacroViews.swift).
    let rytmPadModes = RytmPadsState()
    /// Rytm only: keyboard control (RytmKeyboardHost.swift, RYTM_KEYBOARD.md).
    var rytmKeyboard: RytmKeyboardController?
    var rytmViewKeys: [NSButton] = []
    var rytmRecorder: RytmRecorderPanel?
    /// RYTM › SAMPLER (track sound editor), made on first use.
    var rytmSampler: RytmSamplerWorkspace?
    /// RYTM › SDCR (Sidecar status), made on first use.
    var rytmSidecar: SidecarPanel?
    /// Rytm sampler MON (INPUT MONITOR) and sampler SRC keys in the Monitor column.
    var rytmInputMonitorKey: NSButton?
    var rytmSourceKey: NSButton?
    /// CLOCK / TRANSPORT / MONITOR / APP captions over the Rytm panel's shared controls.
    var rytmSectionLabels: [NSTextField] = []
    /// Rytm only: connection phase (OFFLINE → … → ONLINE), the virtual screen and the frame timer of the boot / power-off.
    var rytmPower = RytmConnectionTracker()
    let rytmDisplay = RytmDisplayView()
    /// GREY | BLACK under the Rytm panel title.
    let rytmFinishSwitch = RytmFinishSwitch(frame: .zero)
    /// SETTINGS → PERFORMANCE: the ECO | BALANCED | FULL keys, their captions and the title leaf (RytmPerformanceSwitch.swift).
    let rytmPerformanceSwitch = RytmPerformanceSwitch(frame: .zero)
    let rytmSettingsLabel = NSTextField(labelWithString: ""), rytmPerformanceLabel = NSTextField(labelWithString: "")
    let rytmEcoLeaf = RytmEcoLeafView(frame: .zero)
    var rytmPerformanceObserver: NSObjectProtocol?
    var rytmScreenStatus = RytmScreenStatus()
    /// Boot / power-off frames, paced by the performance mode's animation rate; nil outside the two animated phases.
    var rytmAnimator: RytmUITicker?
    /// How far the boot had got when the connection was lost, so the power-off fades the pads from what they showed.
    var rytmBootTimeAtLoss: Double?
    let octaMIDILabel = NSTextField(labelWithString: "MIDI tracks")
    /// Column header over the right (T5–T8) half of the mirrored grid; `channelLabel` heads the left half.
    let octaRightChannelLabel = NSTextField(labelWithString: "")
    /// AUDIO / MIDI / SAMPLER / REMOTE page keys in the Octatrack header (tag = `octaPage`).
    var octaTabKeys: [NSButton] = []
    /// Octatrack page: 0 = audio routing, 1 = MIDI tracks, 2 = sampler, 3 = remote; first launch follows the old MIDI-page setting.
    var octaPage = monitorDefaults.object(forKey: "octaPage") as? Int ?? (monitorDefaults.bool(forKey: "octaShowsMIDI") ? 1 : 0) {
        didSet { monitorDefaults.set(octaPage, forKey: "octaPage") }
    }
    var octaShowsMIDI: Bool { octaPage == 1 }
    /// The SAMPLER page, created the first time it is shown (it scans the sample library).
    var octaSampler: OctaSamplerWorkspace?
    /// The REMOTE page (Octatrack Remote), created the first time it is shown so its MIDI client opens only then.
    var octaRemote: OctaRemoteSurface?
    var octaMIDITracks: Set<Int> = Set(monitorDefaults.array(forKey: "octaMIDITracks") as? [Int] ?? []) {
        didSet { monitorDefaults.set(octaMIDITracks.sorted(), forKey: "octaMIDITracks") }
    }
    var channelCount = 0
    let mode = NSSegmentedControl(labels: ["Stereo", "Mono"], trackingMode: .selectOne, target: nil, action: nil)
    let track8Mode = NSSegmentedControl(labels: ["Normal", "Master"], trackingMode: .selectOne, target: nil, action: nil)
    let cueMode = NSSegmentedControl(labels: ["Normal", "Studio"], trackingMode: .selectOne, target: nil, action: nil)
    let button = NSButton(title: "CUE", target: nil, action: nil)
    let volume = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    let status = NSTextField(labelWithString: "Connect by USB, then refresh.")
    var lane: AudioLane?
    var requesting = false
    var desiredListening = false
    var lastTransportRevision = 0
    var cuePausedByUser = false
    init(title: String, preferred: String, y: CGFloat, view: NSView) {
        self.preferred = preferred
        super.init()
        container = view
        transport = MachineTransport(instrument: preferred, endpoints: preferred != "octa" ? nil : (
            source: { OctaMIDIPorts.source(for: .load()) }, destination: { OctaMIDIPorts.destination(for: .load()) }))
        if preferred == "octa" { adoptOctaLook(in: view); installSpaceTransport() }
        if preferred == "rytm" {
            adoptRytmLook(in: view)
            let link = RytmMixerLink()
            link.changed = { [weak self] in self?.showRytmMutes(); self?.mixer?.linkChanged() }
            link.noteReceived = { [weak self] channel in self?.rytmNoteReceived(channel: channel) }
            link.statusChanged = { [weak self] text in self?.showRytmLinkStatus(text) }
            link.machineTrackChanged = { [weak self] track in self?.rytmMachineTrackChanged(track) }
            link.startPolling()
            rytmLink = link
            rytmKeyboard = RytmKeyboardController(owner: self, view: view)
        }
        if preferred == "deluge" {
            adoptDelugeLook(in: view)
            let link = DelugeSongLink()
            link.changed = { [weak self] state in self?.delugeSongChanged(state) }
            delugeLink = link
            installDelugeInstrument(in: view)
        }
        transportStatus.frame = NSRect(x: 18, y: 158, width: 354, height: 32)
        transportStatus.font = .systemFont(ofSize: 11); transportStatus.maximumNumberOfLines = 2
        view.addSubview(transportStatus)
        setupClockControls(in: view)
        for (index, control) in [transportPlay, transportContinue, transportStop].enumerated() {
            control.frame = NSRect(x: 18 + index * 118, y: 192, width: 112, height: 28)
            control.tag = index; control.target = self; control.action = #selector(sendTransport(_:))
            view.addSubview(control)
        }
        let label = titleLabel
        label.stringValue = title
        label.font = .boldSystemFont(ofSize: 16)
        channelLabel.frame = NSRect(x: 24, y: preferred == "octa" ? 449 : 379, width: 360, height: 22)
        mode.frame = NSRect(x: 394, y: preferred == "octa" ? 447 : 377, width: 190, height: 26)
        mode.selectedSegment = 0; mode.target = self; mode.action = #selector(modeChanged)
        mode.isHidden = preferred != "deluge"
        if preferred == "octa" { channelLabel.stringValue = "Channels · pair / L / R" }
        view.addSubview(mode)
        if preferred == "octa" {
            track8Mode.selectedSegment = monitorDefaults.bool(forKey: "octaTrack8Master") ? 1 : 0
            cueMode.selectedSegment = monitorDefaults.bool(forKey: "octaCueStudio") ? 1 : 0
            for (title, control, ypos) in [("Track 8", track8Mode, CGFloat(411)), ("Cue", cueMode, CGFloat(379))] {
                let settingLabel = title == "Track 8" ? track8Label : cueLabel
                settingLabel.frame = NSRect(x: 24, y: ypos + 3, width: 180, height: 22)
                control.frame = NSRect(x: 394, y: ypos, width: 190, height: 26)
                control.target = self; control.action = #selector(octaConfigChanged)
                view.addSubview(settingLabel)
            }
            buildOctaModeKeys(in: view)
            buildOctaMIDIKeys(in: view)
            buildOctaTrackKeys(in: view)
            buildOctaTabs(in: view)
        }
        channelGrid.frame = NSRect(x: 24, y: 166, width: 560, height: 206)
        button.frame = NSRect(x: 282, y: 125, width: 90, height: 30)
        button.target = self; button.action = #selector(toggle)
        button.setButtonType(.pushOnPushOff)
        button.toolTip = "Monitor the selected audio. Turning CUE off manually also sends MIDI Stop."
        playbackMark.frame = NSRect(x: 242, y: 129, width: 32, height: 24)
        playbackMark.image = brandImage(machine: preferred)
        playbackMark.imageScaling = .scaleProportionallyUpOrDown
        playbackMark.isBordered = false; playbackMark.imagePosition = .imageOnly
        playbackMark.target = self; playbackMark.action = #selector(toggle)
        playbackMark.toolTip = preferred == "deluge" ? "Deluge" : "Elektron"
        view.addSubview(playbackMark)
        volumeLabel.frame = NSRect(x: 18, y: 131, width: 52, height: 20)
        volume.frame = NSRect(x: 74, y: 127, width: 155, height: 25)
        volume.target = self; volume.action = #selector(gainChanged)
        status.frame = NSRect(x: 18, y: 77, width: 354, height: 43); status.maximumNumberOfLines = 3
        status.font = .systemFont(ofSize: 11)
        startMachine.frame = NSRect(x: 18, y: 47, width: 165, height: 24)
        startMachine.state = preferred != "rytm" || monitorDefaults.object(forKey: "rytmAutoCue") as? Bool ?? true ? .on : .off
        startMachine.target = self; startMachine.action = #selector(autoListenChanged)
        startMachine.toolTip = "Keep CUE on whenever the machine is connected, also after a reconnect. Turning CUE off by hand pauses this until the next Play."
        view.addSubview(startMachine)
        for item in [label, channelLabel, channelGrid, button, volumeLabel, volume, status] as [NSView] { view.addSubview(item) }
        layoutCompact()
        delugeLink?.start()
    }
    /// Continuous 24 PPQN clock to the machine, on by default so machines in clock-receive mode always run.
    func setupClockControls(in view: NSView) {
        let defaults = monitorDefaults
        let enabled = defaults.object(forKey: "\(preferred)ClockOut") as? Bool ?? true
        let bpm = defaults.object(forKey: "\(preferred)ClockBPM") as? Double ?? 120
        clockToggle.frame = NSRect(x: 18, y: 234, width: 92, height: 24)
        clockToggle.state = enabled ? .on : .off
        clockToggle.target = self; clockToggle.action = #selector(clockToggled)
        clockToggle.toolTip = "Send MIDI Timing Clock continuously, also while stopped. Play/Stop never interrupt it."
        let formatter = NumberFormatter()
        formatter.minimum = NSNumber(value: MIDIClockGenerator.tempoRange.lowerBound)
        formatter.maximum = NSNumber(value: MIDIClockGenerator.tempoRange.upperBound)
        formatter.maximumFractionDigits = 1
        bpmField.formatter = formatter
        bpmField.frame = NSRect(x: 114, y: 234, width: 62, height: 24)
        bpmField.alignment = .right
        bpmField.target = self; bpmField.action = #selector(tempoTyped)
        bpmStepper.frame = NSRect(x: 180, y: 232, width: 19, height: 27)
        bpmStepper.minValue = MIDIClockGenerator.tempoRange.lowerBound
        bpmStepper.maxValue = MIDIClockGenerator.tempoRange.upperBound
        bpmStepper.increment = 1; bpmStepper.valueWraps = false
        bpmStepper.target = self; bpmStepper.action = #selector(tempoStepped)
        bpmLabel.frame = NSRect(x: 204, y: 236, width: 40, height: 20)
        bpmLabel.font = .systemFont(ofSize: 11)
        for item in [clockToggle, bpmField, bpmStepper, bpmLabel] as [NSView] { view.addSubview(item) }
        applyTempo(bpm)
        transport?.setClock(on: enabled)
    }
    func applyTempo(_ value: Double) {
        let bpm = min(max(value, MIDIClockGenerator.tempoRange.lowerBound), MIDIClockGenerator.tempoRange.upperBound)
        transport?.clockBPM = bpm
        bpmStepper.doubleValue = bpm
        bpmField.stringValue = bpm == bpm.rounded() ? String(Int(bpm)) : String(format: "%.1f", bpm)
        monitorDefaults.set(bpm, forKey: "\(preferred)ClockBPM")
    }
    @objc func tempoTyped() { applyTempo(bpmField.doubleValue) }
    @objc func tempoStepped() { applyTempo(bpmStepper.doubleValue) }
    @objc func clockToggled() {
        let on = clockToggle.state == .on
        monitorDefaults.set(on, forKey: "\(preferred)ClockOut")
        transport?.setClock(on: on)
        updateTransportStatus()
    }
    func layoutCompact() {
        if preferred == "octa" { return layoutOcta() }
        if preferred == "rytm" { return layoutRytm() }
        layoutDeluge()
    }
    func reload() {
        guard lane == nil, !requesting else { return }
        let oldID = selectedDevice?.uniqueID
        let previousPair = selectedPair
        if preferred == "octa" { octaBAM = OctaBAMDetector.current() }
        selectedDevice = machineAudioDevice()
        channelButtons.forEach { $0.removeFromSuperview() }; channelButtons.removeAll(); channelNames.removeAll()
        guard let dev = selectedDevice else {
            button.isEnabled = false
            if preferred == "octa" { channelCount = 20; renderChannels(selected: savedOctaChoice) }
            else if preferred == "rytm" { channelCount = 12; renderChannels(selected: selectedPair) }
            else { channelCount = 8; renderChannels(selected: savedDelugeChoice) }
            status.stringValue = preferred == "rytm" ? "Connect Rytm and enable USB AUDIO/MIDI, then refresh."
                : preferred == "octa" ? "No OctaBAM USB audio: AUDIO is off. MIDI and SAMPLER work as usual."
                : "Device not connected. Connect by USB, then refresh."
            return
        }
        button.isEnabled = true
        let count = Int(CMAudioFormatDescriptionGetStreamBasicDescription(dev.activeFormat.formatDescription)?.pointee.mChannelsPerFrame ?? 0)
        channelCount = count
        let initial = oldID == dev.uniqueID ? previousPair : (preferred == "octa" ? savedOctaChoice : preferred == "deluge" ? savedDelugeChoice : 0)
        renderChannels(selected: initial)
        if preferred == "rytm" { status.stringValue = "Drum voices: mono. Main Out: stereo mix." }
        else { status.stringValue = preferred == "octa" && count != 20 ? "Choose a stereo pair. Names depend on the octabam USB layout." : "Choose a channel, then CUE — or press Play on the machine." }
    }
    /// The machine's USB audio input: the Octatrack's is the OctaBAM device CoreAudio identified (matched by UID, never by
    /// a loose name); the others match their name.
    func machineAudioDevice() -> AVCaptureDevice? {
        let devices = AVCaptureDevice.devices(for: .audio)
        guard preferred == "octa" else { return devices.first { $0.localizedName.lowercased().contains(preferred) } }
        guard let uid = octaBAM?.uid else { return nil }
        return devices.first { $0.uniqueID == uid }
    }
    /// Octatrack: follows OctaBAM plug / unplug. Losing it stops the monitor (Auto CUE resumes on return); saved routing stays.
    func octaBAMDevicesChanged() {
        let found = OctaBAMDetector.current()
        guard found != octaBAM else { return }
        if found == nil, lane != nil {
            desiredListening = false
            lane?.stop(); lane = nil; button.title = "CUE"; button.state = .off; button.contentTintColor = nil
        }
        reload()
        keepCueOn()
    }
    func renderChannels(selected: Int) {
        channelButtons.forEach { $0.removeFromSuperview() }; channelButtons.removeAll(); channelNames.removeAll()
        pairLabels.forEach { $0.removeFromSuperview() }; pairLabels.removeAll()
        octaKeys.forEach { $0.removeFromSuperview() }; octaKeys.removeAll()
        guard channelCount > 0 else { return }
        choices = channelChoices(device: preferred, count: channelCount, mono: mono, track8Master: track8Mode.selectedSegment == 1, cueStudio: cueMode.selectedSegment == 1)
        channelNames = choices.map { $0.name }
        if preferred == "octa" { renderPairRows() } else if preferred == "rytm" { renderRytmPads() } else { renderDelugePads() }
        selectedPair = min(max(selected, 0), channelNames.count - 1)
        updateSelection(); showRytmMutes(); layoutCompact()
    }
    @objc func octaConfigChanged() {
        monitorDefaults.set(track8Mode.selectedSegment == 1, forKey: "octaTrack8Master")
        monitorDefaults.set(cueMode.selectedSegment == 1, forKey: "octaCueStudio")
        renderChannels(selected: selectedPair)
        updateOctaModeKeys()
        status.stringValue = "Match these modes to your Octatrack settings. Audio routing stays the same."
    }
    @objc func modeChanged() {
        let newMono = mode.selectedSegment == 1
        guard newMono != mono else { return }
        let previous = choices.indices.contains(selectedPair) ? choices[selectedPair] : ChannelChoice(name: "", index: 0, mono: false)
        let firstChannel = previous.mono ? previous.index : previous.index * 2
        mono = newMono
        renderChannels(selected: 0)
        if let index = choices.firstIndex(where: { ($0.mono ? $0.index == firstChannel : $0.index == firstChannel / 2) }) { selectedPair = index }
        updateSelection()
        applySelection()
        status.stringValue = mono ? "Mono: selected channel plays through both speakers." : "Stereo: left and right channels stay separate."
    }
    func updateSelection() {
        for option in channelButtons {
            let selected = option.tag == selectedPair
            option.state = selected ? .on : .off
        }
        if preferred == "rytm" { showRytmMutes() }
        for key in octaKeys where choices.indices.contains(key.tag) {
            setOctaChannelLight(key, .audioKey(selected: isOctaSelected(choice: key.tag), assigned: octaAudioAssigned(choices[key.tag])))
        }
        updateOctaPairLabels()
        updateOctaMIDIKeys()
    }
    /// Colours the square track keys and the routing-row labels from the routing and MIDI track state.
    func updateOctaPairLabels() {
        let single = octaMonoChannels == nil && choices.indices.contains(selectedPair) ? choices[selectedPair] : nil
        let monitored = octaMonitoredChannels(single: single, channels: octaMonoChannels)
        for (pair, label) in pairLabels.enumerated() where choices.indices.contains(pair * 3) {
            let track = pair < 8
            let light = octaTrackLight(pair: pair, monitored: monitored, assigned: octaAudioAssigned(choices[pair * 3]) || (track && octaMIDIConnected),
                                       midiSelected: track && octaMIDITracks.contains(pair))
            setOctaLabelLight(label, light)
            if octaTrackKeys.indices.contains(pair) { setOctaChannelLight(octaTrackKeys[pair], light) }
        }
    }
    /// The key's channels are in the connected Octatrack's USB audio stream (the unplugged placeholder layout counts as none).
    func octaAudioAssigned(_ choice: ChannelChoice) -> Bool {
        selectedDevice != nil && octaChannels(choice).allSatisfy { $0 < channelCount }
    }
    /// Octatrack: a single choice, or every key whose channels are all Shift-picked (a pair lights when both its channels are).
    func isOctaSelected(choice: Int) -> Bool {
        guard let channels = octaMonoChannels else { return choice == selectedPair }
        return choices.indices.contains(choice) && octaChannels(choices[choice]).isSubset(of: channels)
    }
    /// Shift-click: adds or removes one mono channel, or both channels of a pair; the others keep playing as separate signals.
    func toggleMono(choice: Int) {
        let single = octaMonoChannels == nil && choices.indices.contains(selectedPair) ? choices[selectedPair] : nil
        setOctaChannels(toggleOctaMono(current: octaMonoChannels, single: single, choice: choices[choice]))
    }
    /// Plays exactly `channels` as separate mono signals; one channel becomes that mono key's single choice, none = silence.
    func setOctaChannels(_ channels: Set<Int>) {
        if channels.count == 1, let only = choices.firstIndex(where: { $0.mono && channels.contains($0.index) }) { return select(choice: only) }
        octaMonoChannels = channels
        updateSelection()
        applySelection()
        status.stringValue = channels.isEmpty ? "Nothing selected. Click a pair or channel to play it." : "\(lane == nil ? "Selected" : "Playing"): \(selectionName)"
    }
    /// Status text for what is monitored: one choice name, or the Shift-picked mono channels joined with +.
    var selectionName: String {
        guard preferred == "octa", let channels = octaMonoChannels else { return channelNames.indices.contains(selectedPair) ? channelNames[selectedPair] : "" }
        return choices.filter { $0.mono && channels.contains($0.index) }.map { $0.name }.joined(separator: " + ")
    }
    @objc func selectChannels(_ sender: NSButton) { select(choice: sender.tag) }
    func select(choice: Int) {
        guard choices.indices.contains(choice) else { return }
        selectedPair = choice
        if preferred == "octa" { octaMonoChannels = nil }
        updateSelection()
        applySelection()
        if preferred == "octa" { monitorDefaults.set(choice, forKey: "octaChoice") }
        status.stringValue = "\(lane == nil ? "Selected" : "Playing"): \(channelNames[selectedPair])"
    }
    func applySelection() {
        guard choices.indices.contains(selectedPair) else { return }
        let choice = choices[selectedPair]
        lane?.setCustomMix(preferred == "octa" ? octaMonoChannels.map(octaMonoMix) : nil)
        lane?.setPair(choice.index, mono: choice.mono)
        if preferred == "deluge" { rememberDelugeChoice() }
    }
    @objc func openMixer() { showRytmView(.mixer) }
    @objc func sendTransport(_ sender: NSButton) { sendTransport(tag: sender.tag) }
    /// - Parameter tag: transport key tag: 0 Play, 1 Continue, 2 Stop.
    func sendTransport(tag: Int) {
        // A click flips NSButton.state even on momentary keys, and the hardware cells draw state == .on as lit:
        // without this a clicked Play stays lit after Stop. Only `transportLights` may light these keys.
        for key in [transportPlay, transportContinue, transportStop, transportRecord] { key.state = .off }
        if preferred == "rytm" {
            rytmTransportPressed(tag: tag, recordHeld: NSEvent.modifierFlags.contains(.option))
            return updateTransportStatus()
        }
        let sent: Bool?
        switch tag {
        case 0: sent = transport?.play()
        case 1: sent = transport?.resume()
        default: sent = transport?.stop()
        }
        if sent == true { followMachine(playing: tag != 2) }
        else { status.stringValue = "No MIDI destination. Check USB and transport receive on the machine." }
        updateTransportStatus()
    }
    func updateTransportStatus() {
        guard let (state, hasInput, hasOutput) = transport?.snapshot() else { return }
        transportPlay.isEnabled = hasOutput; transportContinue.isEnabled = hasOutput; transportStop.isEnabled = hasOutput
        if preferred == "octa", octaMIDIConnected != hasOutput { octaMIDIConnected = hasOutput; updateSelection() }
        if preferred == "rytm" { updateRytmPower(present: hasOutput, state: state) }
        let lights = transportLights(playing: state.playing)
        if preferred == "rytm" { updateRytmTransport(state: state, present: hasOutput) } else { setOctaLit(transportPlay, lights.play) }
        if preferred == "deluge" { delugeSynth?.showTransport(playing: state.playing, sent: state.sent) }
        if preferred == "octa" { setOctaLit(transportStop, lights.stop) }
        let playback = state.playing.map { $0 ? "Playing" : state.paused ? "Paused" : "Stopped" } ?? (hasInput ? "Ready" : "MIDI disconnected")
        let reported = state.bpm.map { String(format: " · reports %.1f BPM", $0) } ?? ""
        let statusText = "Machine: \(playback)\(state.sent ? " (sent)" : "")\(reported)\n\(clockDescription(hasOutput: hasOutput))"
        if transportStatus.stringValue != statusText { transportStatus.stringValue = statusText }
        if state.transportRevision != lastTransportRevision {
            lastTransportRevision = state.transportRevision
            if let playing = state.playing { followMachine(playing: playing) }
        }
    }
    func clockDescription(hasOutput: Bool) -> String {
        guard let transport = transport, transport.clockRunning else { return "Clock out: off" }
        guard hasOutput else { return "Clock out: waiting for the machine" }
        if transport.clockConflict { return "Clock out: held, another row already clocks this port" }
        let health = transport.clockHealth
        if health.failed { return "Clock out: MIDI send failed, check USB" }
        let warning = abletonLiveIsRunning() ?" · Live is open: keep its Sync off for this port" : ""
        return "Clock out: \(bpmField.stringValue) BPM, 24 PPQN, runs while stopped\(warning)"
    }
    /// The Rytm stays ready to play: its CUE is always on and cannot be turned off by hand.
    var cueAlwaysOn: Bool { cueAlwaysOnMachines.contains(preferred) && !MonitorHost.isPlugin }
    @objc func autoListenChanged() {
        cuePausedByUser = false; keepCueOn()
        if preferred == "rytm" { rytmAutoCueChanged() }
    }
    /// Auto CUE keeps the audio open whenever the machine is present, unless CUE was turned off by hand.
    func keepCueOn() {
        if preferred == "octa" { octaBAMDevicesChanged() }
        guard startMachine.state == .on || cueAlwaysOn, !cuePausedByUser, lane == nil, !requesting else { return }
        guard machineAudioDevice() != nil else { return }
        reload(); beginListening()
    }
    /// Auto CUE opens the audio on Start/Continue only; Stop leaves it open so the pads stay audible.
    func followMachine(playing: Bool) {
        guard startMachine.state == .on, playing else { return }
        cuePausedByUser = false
        if lane == nil && !requesting { reload(); beginListening() }
        else { desiredListening = true }
    }
    func stopListening(sendMachineStop: Bool = false) {
        let machineStopped = !sendMachineStop || transport?.command(0xFC) == true
        desiredListening = false
        lane?.stop(); lane = nil; button.title = "CUE"; button.state = .off; button.contentTintColor = nil
        status.stringValue = machineStopped ? "Stopped. CUE stays off until you press Play or CUE." : "Audio stopped. MIDI Stop failed: check USB and transport receive."
    }
    @objc func gainChanged() { lane?.setGain(Float(volume.doubleValue)) }
    @objc func toggle() {
        button.state = lane == nil ? .off : .on
        if cueAlwaysOn && (lane != nil || requesting) { status.stringValue = "CUE stays on: the Rytm is always ready to play."; return }
        if lane != nil || requesting { cuePausedByUser = true; stopListening(sendMachineStop: true); updateTransportStatus(); return }
        cuePausedByUser = false
        beginListening()
    }
    func beginListening() {
        guard lane == nil, !requesting, let selected = selectedDevice, !channelNames.isEmpty else { return }
        desiredListening = true
        requesting = true; button.isEnabled = false; 
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.requesting = false; self.button.isEnabled = true
                guard self.desiredListening else { return }
                guard allowed else {
                                        self.status.stringValue = "Allow microphone access in System Settings → Privacy & Security → Microphone."; return
                }
                let lane = AudioLane()
                lane.gain = Float(self.volume.doubleValue)
                lane.errorHandler = { [weak self] text in
                    guard let self = self else { return }
                    self.desiredListening = false
                    self.lane?.stop(); self.lane = nil
                    self.button.title = "CUE"; self.button.state = .off; self.button.contentTintColor = nil
                    self.status.stringValue = text
                }
                do {
                    try lane.start(device: selected, pair: self.choices[self.selectedPair].index, mono: self.choices[self.selectedPair].mono)
                    self.lane = lane; self.mixer?.applyComputerMix()
                    if self.preferred == "octa" { self.applySelection() }
                    self.button.title = "CUE ON"; self.button.state = .on; self.button.contentTintColor = .systemGreen
                    self.status.stringValue = "Playing: \(self.selectionName)"

                } catch {
                    lane.stop();                     self.status.stringValue = error.localizedDescription
                }
            }
        }
    }
}

private var abletonCheck: (at: TimeInterval, running: Bool) = (-.infinity, false)
/// Whether Ableton Live is open, re-checked at most every 2 s: the status line refreshes at 20 Hz and
/// `runningApplications` is a cross-process query.
func abletonLiveIsRunning() -> Bool {
    let now = Date.timeIntervalSinceReferenceDate
    if now - abletonCheck.at > 2 {
        let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier?.lowercased().contains("ableton") == true }
        abletonCheck = (now, running)
    }
    return abletonCheck.running
}

/// Machines whose CUE is locked on (reopened within 2 s after any dropout or reconnect).
let cueAlwaysOnMachines: Set<String> = ["rytm"]

final class Monitor: NSObject, NSApplicationDelegate {
    var animationTimer: Timer?
    var cueTimer: Timer?
    var idleImages: [NSImage] = []
    /// Last state drawn per menu-bar item; nil forces the next draw.
    var markStates: [PlaybackMarkState?] = []
    var items: [NSStatusItem] = []
    var shortNames: [String] = []
    /// Machines this bundle shows, from Info.plist `MonitorMachines`; the DLG and Elektron apps share one binary.
    static let allMachines = [("DLG", "Deluge", "deluge"), ("OCT", "Octatrack MKII · octabam", "octa"), ("RYTM", "Analog Rytm MKII", "rytm")]
    static var bundledMachines: [(String, String, String)] {
        guard let wanted = Bundle.main.object(forInfoDictionaryKey: "MonitorMachines") as? [String] else { return allMachines }
        return allMachines.filter { wanted.contains($0.2) }
    }
    /// Machine → hardware key in the Avocado Live Loader catalog (right-click "Max for Live" submenu).
    static let liveHardware = ["deluge": "deluge", "octa": "octatrack", "rytm": "analogRytm"]
    var popovers: [NSPopover] = []
    var rows: [LaneControls] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        for (index, spec) in Monitor.bundledMachines.enumerated() {
            shortNames.append(spec.0)
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                // Logo only: each mark already identifies its machine, and the name cost menu-bar space.
                button.image = brandImage(machine: spec.2)
                button.imagePosition = .imageOnly
                button.toolTip = "\(spec.1) USB audio — logo: listen/stop; right-click or ⌥-click: channels"
                button.target = self
                button.action = #selector(showControls(_:))
                button.tag = index
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            // The system persists each item's visibility under its autosave name across launches.
            item.autosaveName = "USBMonitor.\(spec.0)"
            let controller = NSViewController()
            controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 390, height: 320))
            let row = LaneControls(title: spec.1, preferred: spec.2, y: 115, view: controller.view)
            rows.append(row)
            let refresh = NSButton(title: "Refresh devices", target: self, action: #selector(reload))
            refresh.frame = NSRect(x: 188, y: 46, width: 105, height: 26)
            refresh.title = "Refresh"
            controller.view.addSubview(refresh)
            let quit = NSButton(title: "Quit all", target: self, action: #selector(quitApp))
            quit.frame = NSRect(x: 302, y: 46, width: 70, height: 26)
            quit.title = "Quit"
            controller.view.addSubview(quit)
            let note = NSTextField(labelWithString: "Output: Mac Sound settings · speakers / RME")
            note.font = .systemFont(ofSize: 11)
            note.frame = NSRect(x: 18, y: 13, width: 354, height: 22)
            controller.view.addSubview(note)
            let popover = NSPopover()
            if spec.2 == "deluge" { for key in [refresh, quit] { applyDelugePad(key, fontSize: 12) } }
            else { for key in [refresh, quit] { styleHardwareKey(key, family: .function, light: octaOrange, fontSize: 14) } }
            row.hardwareFooter = [refresh, quit, note]
            row.layoutCompact()
            popover.appearance = NSAppearance(named: .darkAqua)
            popover.contentViewController = controller
            popover.contentSize = controller.view.frame.size
            popover.behavior = .transient
            row.sizeChanged = { [weak popover] size in popover?.contentSize = size }
            idleImages.append(brandImage(machine: spec.2))
            items.append(item); popovers.append(popover)
        }
        if items.allSatisfy({ !$0.isVisible }) { showAllItems() }
        if rows.contains(where: { $0.preferred == "rytm" }) { SidecarWatch.shared.start() }
        reload()
        rows.forEach { $0.keepCueOn() }
        OctaBAMDetector.observe { [weak self] in self?.rows.filter { $0.preferred == "octa" }.forEach { $0.octaBAMDevicesChanged() } }
        cueTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.rows.forEach { $0.keepCueOn() } }
        if CommandLine.arguments.contains("--show-mixer") { rows.first { $0.preferred == "rytm" }?.openMixer() }
        if CommandLine.arguments.contains("--show-recorder") { rows.first { $0.preferred == "rytm" }?.showRytmView(.recorder) }
        for (index, row) in rows.enumerated() where CommandLine.arguments.contains("--show-\(row.preferred)") {
            guard let anchor = items[index].button else { continue }
            popovers[index].show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(panelRequested(_:)),
            name: Monitor.togglePanelNotification, object: nil, suspensionBehavior: .deliverImmediately)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.updatePlaybackMarks() }
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func updatePlaybackMarks() {
        if markStates.count != rows.count { markStates = Array(repeating: nil, count: rows.count) }
        for (index, row) in rows.enumerated() {
            row.updateTransportStatus()
            if row.preferred == "deluge" { row.updateDelugeSignals() }
            let envelope = row.lane?.visualEnvelope()
            let sidecar = row.preferred == "rytm" ? SidecarWatch.shared : nil
            let state = PlaybackMarkState(bars: envelope.map(waveformBars), dot: sidecar?.dot ?? .none,
                                          sidecarNote: sidecar?.tooltipText ?? "")
            if markStates[index] == state { continue }
            markStates[index] = state
            let image = envelope.map(waveformImage) ?? idleImages[index]
            items[index].button?.image = sidecar.map { sidecarDotted(image, $0.dot) } ?? image
            row.playbackMark.image = image
            row.playbackMark.toolTip = row.lane == nil ? "Click to listen" : "Click to stop"
            let sidecarNote = sidecar?.tooltipText.map { " · \($0)" } ?? ""
            items[index].button?.toolTip = "\(row.preferred.uppercased()): \(row.lane == nil ? "logo to listen" : "logo to stop"); right-click or ⌥-click for channels\(sidecarNote)"
        }
    }
    @objc func showControls(_ sender: NSStatusBarButton) {
        let index = sender.tag
        if NSApp.currentEvent?.type == .rightMouseUp { showItemMenu(index: index, from: sender); return }
        let settingsClick = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        let hitLogo: Bool
        if let event = NSApp.currentEvent, let cell = sender.cell {
            let point = sender.convert(event.locationInWindow, from: nil)
            let logoRect = cell.imageRect(forBounds: sender.bounds)
            hitLogo = logoRect.contains(point)
        } else { hitLogo = false }
        if !settingsClick && hitLogo {
            rows[index].reload()
            if rows[index].selectedDevice != nil {
                popovers.forEach { $0.performClose(nil) }
                rows[index].toggle()
                updatePlaybackMarks()
                return
            }
            // Show connection guidance when the requested instrument is unplugged.
        }
        let popover = popovers[index]
        if popover.isShown { popover.performClose(nil) }
        else {
            popovers.forEach { $0.performClose(nil) }
            rows[index].reload()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    /// Right-click menu: channels, plus a "Show in Menu Bar" choice per instrument item.
    func showItemMenu(index: Int, from button: NSStatusBarButton) {
        let menu = NSMenu()
        let channels = NSMenuItem(title: "Channels…", action: #selector(openChannels(_:)), keyEquivalent: "")
        channels.target = self; channels.tag = index
        menu.addItem(channels)
        if Monitor.bundledMachines[index].2 == "octa" {
            let remote = NSMenuItem(title: "Octatrack Remote…", action: #selector(openOctaRemote), keyEquivalent: "")
            remote.target = self
            menu.addItem(remote)
            let card = NSMenuItem(title: "Octatrack Card…", action: #selector(openOctaCard), keyEquivalent: "")
            card.target = self
            menu.addItem(card)
        }
        if let hardware = Monitor.liveHardware[rows[index].preferred],
           let liveDevices = LiveDeviceMenu.shared.menuItem(for: [hardware]) {
            menu.addItem(.separator())
            menu.addItem(liveDevices)
        }
        menu.addItem(.separator())
        let header = NSMenuItem(title: "Show in Menu Bar", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for (itemIndex, item) in items.enumerated() {
            let toggle = NSMenuItem(title: shortNames[itemIndex], action: #selector(toggleItemVisibility(_:)), keyEquivalent: "")
            toggle.target = self; toggle.tag = itemIndex
            toggle.state = item.isVisible ? .on : .off
            menu.addItem(toggle)
        }
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "Hidden items return when the app is opened again", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(.separator())
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "USB Instrument Monitor"
        let quit = NSMenuItem(title: "Quit \(appName)", action: #selector(quitApp), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }
    /// Right-click "Octatrack Remote…": opens the Octatrack panel on its REMOTE tab.
    @objc func openOctaRemote() {
        guard let index = rows.firstIndex(where: { $0.preferred == "octa" }) else { return }
        rows[index].octaPage = 3
        rows[index].layoutOcta()
        items[index].isVisible = true
        showPopover(index)
    }
    @objc func openOctaCard() { showOctaCard() }
    @objc func openChannels(_ sender: NSMenuItem) { showPopover(sender.tag) }
    func showPopover(_ index: Int) {
        guard let button = items[index].button else { return }
        popovers.forEach { $0.performClose(nil) }
        rows[index].reload()
        popovers[index].show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Posted by the TotalMix Hotkey agent (Shift+Space+R/O/D); `object` is the machine id, e.g. "rytm".
    static let togglePanelNotification = Notification.Name("local.monitor.togglePanel")
    @objc func panelRequested(_ notification: Notification) {
        guard let machine = notification.object as? String,
              let index = rows.firstIndex(where: { $0.preferred == machine }) else { return }
        if popovers[index].isShown { popovers[index].performClose(nil); return }
        items[index].isVisible = true
        showPopover(index)
    }
    @objc func toggleItemVisibility(_ sender: NSMenuItem) {
        let item = items[sender.tag]
        if item.isVisible { popovers[sender.tag].performClose(nil) }
        item.isVisible.toggle()
    }
    func showAllItems() { items.forEach { $0.isVisible = true } }
    /// Opening the app again (Finder, Spotlight, `open`) brings back every hidden item.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showAllItems(); return false
    }
    @objc func reload() { rows.forEach { $0.reload() } }
    @objc func quitApp() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { animationTimer?.invalidate(); cueTimer?.invalidate(); rows.forEach { $0.lane?.stop() } }
}
