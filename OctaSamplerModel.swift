import Foundation

// Octatrack SAMPLER tab: pure rules for slicing, the slice chain and its export. File I/O, audition and the card live in
// OctaSamplerAudio.swift. WAV and .ot writing is the Octatrack Slicer's exporter (its Core sources are compiled in by build.sh).

/// Sampler tunables in one place.
enum OctaSamplerConfig {
    /// Slices one .ot holds.
    static let maxSlices = SliceImport.maxSlices
    static let sampleRate = OctatrackExport.sampleRate
    /// Chains sent to the card land here, under the set root.
    static let cardFolder = "AUDIO/CHAINS"
    static let defaultExportFolder = OctaCardPaths.hardware.appendingPathComponent("Octatrack Chains")
    static let sampleLibrary = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Music/Music Production/Samples/User Library/Samples")
    static let browsableExtensions: Set<String> = ["wav", "aif", "aiff", "flac", "mp3", "m4a", "caf"]
    /// Miniature waveform columns stored with each chain block.
    static let blockPeakCount = 40
    static let gridCounts = [2, 4, 8, 12, 16, 24, 32, 48, 64]
    static let autoSensitivities = [0.2, 0.35, 0.5, 0.65, 0.8, 0.95]
    /// Decoded sources kept in memory while browsing.
    static let sourceCacheSize = 12
    /// A second EXPORT / SEND press within this many seconds confirms splitting a chain longer than `maxSlices`.
    static let splitConfirmSeconds: TimeInterval = 6
}

// MARK: Slicing

/// How the loaded source is cut into slices on the waveform.
enum OctaSliceMode: Int, CaseIterable {
    case whole, grid, auto, ot
    var title: String { ["FILE", "GRID", "AUTO", ".OT"][rawValue] }
}

/// Equal cells; boundaries rounded to the nearest frame so they always add up to `total`.
/// - Parameters: total: source length in frames; count: wanted slices.
/// - Returns: at most `total` contiguous slices covering the whole source.
func octaGridSlices(total: Int, count: Int) -> [Slice] {
    let cells = max(1, min(count, total))
    guard total > 0 else { return [] }
    let edges = (0...cells).map { Int((Double($0) * Double(total) / Double(cells)).rounded()) }
    return (0..<cells).map { Slice(id: $0 + 1, start: edges[$0], end: edges[$0 + 1]) }
}

/// Transient slices from the Slicer's onset detector; the first slice always starts at frame 0.
/// - Parameters: mono: mixdown; sampleRate: its rate; sensitivity: 0…1, higher keeps weaker onsets.
func octaAutoSlices(mono: [Float], sampleRate: Int, sensitivity: Double) -> [Slice] {
    let onsets = OnsetDetector.filter(OnsetDetector.detect(mono: mono, sampleRate: sampleRate), sensitivity: sensitivity)
    // Onsets closer than 10 ms to the start would leave a click-sized first slice.
    let minimum = sampleRate / 100
    return SliceImport.fromStarts([0] + onsets.map(\.frame).filter { $0 >= minimum }, total: mono.count)
}

/// Peak level per column across `range`, for waveform drawing.
/// - Returns: `count` values in 0…1.
func octaPeaks(_ mono: [Float], range: Range<Int>, count: Int) -> [Float] {
    guard count > 0, !range.isEmpty else { return Array(repeating: 0, count: max(0, count)) }
    let lower = max(0, range.lowerBound), upper = min(mono.count, range.upperBound), span = Double(upper - lower) / Double(count)
    guard upper > lower else { return Array(repeating: 0, count: count) }
    return (0..<count).map { column in
        let from = lower + Int(Double(column) * span), to = max(from + 1, min(upper, lower + Int(Double(column + 1) * span)))
        var peak: Float = 0
        for index in from..<to { peak = max(peak, abs(mono[index])) }
        return min(1, peak)
    }
}

// MARK: Chain

/// One block of the slice chain: a frame range of a source file, independent of what the browser shows now.
struct OctaChainBlock: Codable, Equatable {
    var id = UUID()
    var source: URL
    /// Slice number in the source's slicing when it was added (1-based).
    var slice: Int
    /// Source frames, end exclusive.
    var start: Int
    var end: Int
    var sourceRate: Int
    var peaks: [Float]
    var name: String { source.deletingPathExtension().lastPathComponent }
    var frames: Int { end - start }
    /// Length in the exported 44.1 kHz chain: the source length at 44.1 kHz, otherwise mapped like the Slicer maps markers.
    var exportFrames: Int {
        Resampler.mapFrame(end, from: sourceRate, to: OctaSamplerConfig.sampleRate) - Resampler.mapFrame(start, from: sourceRate, to: OctaSamplerConfig.sampleRate)
    }
    /// A copy with a fresh identity (duplicate).
    func copy() -> OctaChainBlock { var block = self; block.id = UUID(); return block }
}

/// Moves the selected blocks, keeping their relative order, so the group lands at `destination`.
/// - Parameter destination: insertion index in the chain as it is before the move (0…count).
func octaChainMoving(_ blocks: [OctaChainBlock], ids: Set<UUID>, to destination: Int) -> [OctaChainBlock] {
    let moving = blocks.filter { ids.contains($0.id) }
    let insertAt = blocks.prefix(max(0, min(destination, blocks.count))).filter { !ids.contains($0.id) }.count
    var rest = blocks.filter { !ids.contains($0.id) }
    rest.insert(contentsOf: moving, at: insertAt)
    return rest
}

/// Inserts a copy of every selected block right after it.
/// - Returns: the new chain and the copies' ids (the new selection).
func octaChainDuplicating(_ blocks: [OctaChainBlock], ids: Set<UUID>) -> (blocks: [OctaChainBlock], copies: Set<UUID>) {
    var result: [OctaChainBlock] = [], copies = Set<UUID>()
    for block in blocks {
        result.append(block)
        if ids.contains(block.id) { let copy = block.copy(); result.append(copy); copies.insert(copy.id) }
    }
    return (result, copies)
}

func octaChainRemoving(_ blocks: [OctaChainBlock], ids: Set<UUID>) -> [OctaChainBlock] { blocks.filter { !ids.contains($0.id) } }

/// Index ranges of the export parts: one per `limit` blocks, in chain order.
func octaChainParts(count: Int, limit: Int = OctaSamplerConfig.maxSlices) -> [Range<Int>] {
    stride(from: 0, to: count, by: limit).map { $0..<min($0 + limit, count) }
}

/// File base names for the parts: the card-safe base alone, or `BASE_01`, `BASE_02`… kept within the 32-character limit.
func octaChainPartNames(base: String, parts: Int) -> [String] {
    let clean = OctatrackExport.sanitize(base)
    guard parts > 1 else { return [clean] }
    let width = max(2, String(parts).count)
    let stem = String(clean.prefix(32 - width - 1))
    return (1...parts).map { stem + "_" + String(format: "%0\(width)d", $0) }
}

/// The first base (`NAME`, `NAME_2`, `NAME_3`…) whose part names are all free, so nothing existing is ever replaced.
/// - Parameter taken: true when a `.wav` or `.ot` with that base name already exists at the destination.
func octaFreePartNames(base: String, parts: Int, taken: (String) -> Bool) -> [String] {
    let clean = OctatrackExport.sanitize(base)
    for attempt in 1... {
        let candidate = attempt == 1 ? clean : String(clean.prefix(32 - 1 - String(attempt).count)) + "_\(attempt)"
        let names = octaChainPartNames(base: candidate, parts: parts)
        if !names.contains(where: taken) { return names }
    }
    return []
}

// MARK: Rendering

/// Format of the exported chain: Octatrack-native 44.1 kHz PCM, stereo when any slice is stereo,
/// 16-bit only when every source is 16-bit PCM (so nothing is truncated).
struct OctaChainTarget: Equatable {
    var channels: Int
    var bits: Int
    var format: WAVFormat { WAVFormat(encoding: .pcm, channels: channels, sampleRate: OctaSamplerConfig.sampleRate, bitsPerSample: bits) }
    init(channels: Int, bits: Int) { self.channels = channels; self.bits = bits }
    init(_ sources: [WAVFormat]) {
        channels = sources.contains { $0.channels > 1 } ? 2 : 1
        bits = sources.allSatisfy { $0.encoding == .pcm && $0.bitsPerSample == 16 } ? 16 : 24
    }
}

enum OctaChainError: LocalizedError {
    case empty, missingSource(String), changedSource(String), tooManySlices(Int), verification(String)
    var errorDescription: String? {
        switch self {
        case .empty: return "The chain is empty."
        case let .missingSource(name): return "\(name) can no longer be read."
        case let .changedSource(name): return "\(name) is shorter than when its slice was added."
        case let .tooManySlices(count): return "\(count) slices: one .ot holds \(OctaSamplerConfig.maxSlices)."
        case let .verification(reason): return "Export check failed: \(reason)"
        }
    }
}

/// One slice as target-format PCM bytes. A source already in the target format is copied bit-exact; anything else is
/// converted with the Slicer's resampler and trimmed or padded to `exportFrames`, so slice lengths never drift.
func octaChainSegment(_ block: OctaChainBlock, source: WAVFile, target: OctaChainTarget) throws -> Data {
    guard block.start >= 0, block.end <= source.frameCount, block.end > block.start else { throw OctaChainError.changedSource(block.name) }
    let piece = source.slice(frames: block.start..<block.end)
    if piece.format == target.format { return piece.data }
    var channels = piece.floatChannels()
    if source.format.sampleRate != target.format.sampleRate {
        channels = try Resampler.resample(channels: channels, from: source.format.sampleRate, to: target.format.sampleRate)
    }
    let frames = block.exportFrames
    channels = channels.map { channel in channel.count >= frames ? Array(channel.prefix(frames)) : channel + Array(repeating: 0, count: frames - channel.count) }
    let fitted = target.channels == 1 ? [channels[0]] : [channels[0], channels.count > 1 ? channels[1] : channels[0]]
    return WAVFile.fromFloat(channels: fitted, sampleRate: target.format.sampleRate, bits: target.bits).data
}

/// The chain's audio in order, plus each block's length in output frames. Used by Play Chain and by every export part.
func octaChainAudio(_ blocks: [OctaChainBlock], sources: [URL: WAVFile]) throws -> (wav: WAVFile, lengths: [Int]) {
    guard !blocks.isEmpty else { throw OctaChainError.empty }
    let formats = try blocks.map { block -> WAVFormat in
        guard let source = sources[block.source] else { throw OctaChainError.missingSource(block.name) }
        return source.format
    }
    let target = OctaChainTarget(formats)
    var data = Data(), lengths: [Int] = []
    for block in blocks {
        let segment = try octaChainSegment(block, source: sources[block.source]!, target: target)
        data.append(segment); lengths.append(segment.count / target.format.bytesPerFrame)
    }
    return (WAVFile(format: target.format, data: data), lengths)
}

/// Contiguous slices for blocks of these lengths: each starts where the previous ended.
func octaChainSlices(lengths: [Int], labels: [String] = []) -> [Slice] {
    var start = 0
    return lengths.enumerated().map { index, length in
        defer { start += length }
        return Slice(id: index + 1, start: start, end: start + length, label: index < labels.count ? labels[index] : "")
    }
}

/// One export part through the Slicer's exporter: WAV + .ot with a slice per block.
/// - Parameter bpm: tempo written to the .ot (timestretch is off, so it only labels the sample).
func octaRenderChainPart(_ blocks: [OctaChainBlock], sources: [URL: WAVFile], bpm: Double) throws -> (result: OctatrackExportResult, lengths: [Int]) {
    guard blocks.count <= OctaSamplerConfig.maxSlices else { throw OctaChainError.tooManySlices(blocks.count) }
    let audio = try octaChainAudio(blocks, sources: sources)
    var options = OctatrackExportOptions()
    options.bits = audio.wav.format.bitsPerSample
    options.bpm = bpm
    let result = try OctatrackExport.render(source: audio.wav, slices: octaChainSlices(lengths: audio.lengths, labels: blocks.map(\.name)), options: options)
    return (result, audio.lengths)
}

// MARK: Verification

/// Reads a written pair back and checks it against the chain: Octatrack audio rules (the card arranger's check), WAV length,
/// the .ot checksum and value rules, and every slice boundary.
/// - Parameters: wav, ot: the bytes as they are on disk; lengths: expected frames per slice, in chain order.
/// - Returns: a one-line description for the status line.
func octaVerifyChainPair(wav: Data, ot: Data, lengths: [Int]) throws -> String {
    let info = octaSampleInfo(wav)
    let compatibility = OctaCompatibility.of(info)
    guard compatibility == .ready, let info else { throw OctaChainError.verification("audio \(compatibility.label)") }
    let audio: WAVFile
    do { audio = try WAVFile.parse(wav) } catch { throw OctaChainError.verification(error.localizedDescription) }
    let total = lengths.reduce(0, +)
    guard audio.format.encoding == .pcm, audio.frameCount == total else {
        throw OctaChainError.verification("WAV has \(audio.frameCount) frames, chain has \(total)")
    }
    let settings: OTFile
    do { settings = try OTFile.decode(ot); try settings.validate() } catch { throw OctaChainError.verification(error.localizedDescription) }
    guard settings.slices.count == lengths.count, lengths.count <= OctaSamplerConfig.maxSlices else {
        throw OctaChainError.verification(".ot has \(settings.slices.count) slices, chain has \(lengths.count)")
    }
    for (index, (slice, expected)) in zip(settings.slices, octaChainSlices(lengths: lengths)).enumerated()
    where Int(slice.start) != expected.start || Int(slice.end) != expected.end {
        throw OctaChainError.verification("slice \(index + 1) is \(slice.start)–\(slice.end), expected \(expected.start)–\(expected.end)")
    }
    guard settings.trimStart == 0, Int(settings.trimEnd) == total else { throw OctaChainError.verification(".ot trim does not cover the WAV") }
    return "\(lengths.count) slices · \(String(format: "%.2f", Double(total) / Double(info.sampleRate))) s · \(info.bits)-bit \(info.channels == 2 ? "stereo" : "mono")"
}

// MARK: Card destination

/// What the file system says about the Octatrack card; probed in OctaSamplerAudio.swift.
struct OctaCardProbe: Equatable {
    var mounted = false
    var setFound = false
    /// The set's AUDIO folder could be listed (no permission refusal).
    var listable = false
    var writable = false
}

/// Whether chains can be sent to the card. Separate from the MIDI connection: a MIDI port never implies file access.
enum OctaCardState: Equatable {
    case notMounted, noSet, noAccess, readOnly, ready
    var canSend: Bool { self == .ready }
    var label: String {
        switch self {
        case .notMounted: return "CARD NOT MOUNTED"
        case .noSet: return "CARD: NO \(OctaCardPaths.currentSetName)"
        case .noAccess: return "CARD: NO ACCESS"
        case .readOnly: return "CARD READ-ONLY"
        case .ready: return "CARD READY"
        }
    }
    var help: String {
        switch self {
        case .notMounted: return "Put the Octatrack in USB DISK MODE to send. Export saves locally."
        case .noSet: return "\(OctaCardPaths.cardVolume.lastPathComponent) is mounted but \(OctaCardPaths.currentSetName)/AUDIO is missing."
        case .noAccess: return "macOS refused to list the card. Allow Removable Volumes for Elektron in Privacy & Security."
        case .readOnly: return "The card is mounted read-only (lock switch or file system)."
        case .ready: return "Sends to \(OctaCardPaths.cardVolume.lastPathComponent)/\(OctaCardPaths.currentSetName)/\(OctaSamplerConfig.cardFolder)."
        }
    }
    init(_ probe: OctaCardProbe) {
        if !probe.mounted { self = .notMounted } else if !probe.setFound { self = .noSet }
        else if !probe.listable { self = .noAccess } else if !probe.writable { self = .readOnly } else { self = .ready }
    }
}

// MARK: Self-test

/// Pure checks plus a real export round trip in a temporary folder (no card, no hardware).
func octaSamplerSelfTest() -> String {
    let url = { (name: String) in URL(fileURLWithPath: "/tmp/\(name).wav") }
    let block = { (name: String, slice: Int, start: Int, end: Int, rate: Int) in
        OctaChainBlock(source: url(name), slice: slice, start: start, end: end, sourceRate: rate, peaks: [])
    }
    let a = block("A", 1, 0, 100, 44_100), b = block("B", 2, 100, 300, 44_100), c = block("C", 1, 0, 48, 48_000), d = block("A", 3, 200, 250, 44_100)
    let chain = [a, b, c, d]
    precondition(octaChainMoving(chain, ids: [d.id], to: 0).map(\.id) == [d, a, b, c].map(\.id), "move to front")
    precondition(octaChainMoving(chain, ids: [a.id, c.id], to: 4).map(\.id) == [b, d, a, c].map(\.id), "group to end, order kept")
    precondition(octaChainMoving(chain, ids: [a.id], to: 2).map(\.id) == [b, a, c, d].map(\.id), "move right")
    let duplicated = octaChainDuplicating(chain, ids: [b.id])
    precondition(duplicated.blocks.count == 5 && duplicated.blocks[2].start == 100 && duplicated.copies == [duplicated.blocks[2].id] && duplicated.blocks[2].id != b.id)
    precondition(octaChainRemoving(chain, ids: [a.id, d.id]).map(\.id) == [b, c].map(\.id))
    precondition(c.exportFrames == 44 && a.exportFrames == 100, "48 kHz slice length maps to 44.1 kHz")
    precondition(octaChainParts(count: 130) == [0..<64, 64..<128, 128..<130] && octaChainParts(count: 64) == [0..<64])
    let names = octaChainPartNames(base: "My Chain With A Very Long Name Indeed", parts: 3)
    precondition(names.count == 3 && names.allSatisfy { $0.count <= 32 && $0.hasSuffix("_0\(names.firstIndex(of: $0)! + 1)") })
    precondition(octaFreePartNames(base: "KIT", parts: 1) { $0 == "KIT" } == ["KIT_2"])
    precondition(octaFreePartNames(base: "KIT", parts: 2) { $0 == "KIT_02" } == ["KIT_2_01", "KIT_2_02"])
    precondition(octaGridSlices(total: 10, count: 3).map(\.length) == [3, 4, 3] && octaGridSlices(total: 2, count: 8).count == 2)
    precondition(OctaChainTarget([WAVFormat(encoding: .pcm, channels: 1, sampleRate: 48_000, bitsPerSample: 16)]) == OctaChainTarget(channels: 1, bits: 16))
    precondition(OctaChainTarget([WAVFormat(encoding: .pcm, channels: 1, sampleRate: 44_100, bitsPerSample: 16),
                                  WAVFormat(encoding: .float, channels: 2, sampleRate: 44_100, bitsPerSample: 32)]) == OctaChainTarget(channels: 2, bits: 24))
    precondition(OctaCardState(OctaCardProbe()) == .notMounted && !OctaCardState(OctaCardProbe(mounted: true, setFound: true, listable: true)).canSend)
    precondition(OctaCardState(OctaCardProbe(mounted: true, setFound: true, listable: false, writable: true)) == .noAccess)
    precondition(OctaCardState(OctaCardProbe(mounted: true, setFound: true, listable: true, writable: true)).canSend)

    // Three sources in different formats, slices from all of them, rendered through the Slicer exporter and read back.
    let ramp = { (frames: Int, channels: Int) in (0..<channels).map { ch in (0..<frames).map { Float(($0 + ch * 7) % 200) / 400 - 0.25 } } }
    let stereo24 = WAVFile.fromFloat(channels: ramp(1000, 2), sampleRate: 44_100, bits: 24)
    let mono16 = WAVFile.fromFloat(channels: ramp(800, 1), sampleRate: 44_100, bits: 16)
    let mono48k = WAVFile.fromFloat(channels: ramp(960, 1), sampleRate: 48_000, bits: 16)
    let sources = [url("S"): stereo24, url("M"): mono16, url("K"): mono48k]
    let mixed = [block("S", 1, 0, 250, 44_100), block("M", 4, 600, 800, 44_100), block("K", 2, 480, 960, 48_000), block("S", 3, 500, 1000, 44_100)]
    let part = try! octaRenderChainPart(mixed, sources: sources, bpm: 126)
    precondition(part.lengths == [250, 200, 441, 500], "individual slice lengths preserved")
    precondition(part.result.passthrough && part.result.wav.format == OctaChainTarget(channels: 2, bits: 24).format)
    let firstSource = stereo24.slice(frames: 0..<250).data, firstOut = part.result.wav.slice(frames: 0..<250).data
    precondition(firstSource == firstOut, "matching source copied bit-exact")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("octa-sampler-selftest-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let written = try! OctatrackExport.write(part.result, to: folder, baseName: "SELFTEST")
    let summary = try! octaVerifyChainPair(wav: Data(contentsOf: written[0]), ot: Data(contentsOf: written[1]), lengths: part.lengths)
    precondition(summary.hasPrefix("4 slices"), summary)
    precondition((try? OctatrackExport.write(part.result, to: folder, baseName: "SELFTEST")) == nil, "existing pair never overwritten")
    let shifted = try? octaVerifyChainPair(wav: Data(contentsOf: written[0]), ot: Data(contentsOf: written[1]), lengths: [251, 199, 441, 500])
    precondition(shifted == nil, "a boundary one frame off is rejected")
    return "PASS: Octatrack sampler: chain move / duplicate / remove, 64-slice parts + free names, 3-format chain → one 44.1k WAV + .ot, slice lengths kept, read-back boundary check, never overwrites"
}
