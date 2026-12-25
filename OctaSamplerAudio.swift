import AVFoundation

// Octatrack SAMPLER tab: decoding, audition, the card probe and the export / send pipeline. Rules are in OctaSamplerModel.swift.

/// Decodes any file Core Audio reads. WAV goes through the exporter's own reader so 44.1 kHz PCM stays bit-exact;
/// other formats become PCM at their own rate (16-bit sources stay 16-bit, everything else 24-bit).
func octaLoadAudio(_ url: URL) throws -> WAVFile {
    if url.pathExtension.lowercased() == "wav", let wav = try? WAVFile.read(url: url) { return wav }
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw OctaChainError.missingSource(url.lastPathComponent)
    }
    try file.read(into: buffer)
    guard let data = buffer.floatChannelData else { throw OctaChainError.missingSource(url.lastPathComponent) }
    let frames = Int(buffer.frameLength)
    let channels = (0..<min(Int(format.channelCount), 2)).map { Array(UnsafeBufferPointer(start: data[$0], count: frames)) }
    let bits = (file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int) == 16 ? 16 : 24
    return WAVFile.fromFloat(channels: channels, sampleRate: Int(file.fileFormat.sampleRate), bits: bits)
}

/// A decoded source as the waveform shows it.
struct OctaSamplerSource {
    let url: URL
    let wav: WAVFile
    let mono: [Float]
    /// Slices from a matching `.ot` sidecar (the Octatrack's own slicing), when one exists.
    let otSlices: [Slice]?
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Recently used sources, so browsing back and Play Chain do not decode again.
final class OctaSourceCache {
    private var entries: [URL: OctaSamplerSource] = [:]
    private var order: [URL] = []
    private let lock = NSLock()

    /// The cached source, or a fresh decode of the file.
    func source(_ url: URL) throws -> OctaSamplerSource {
        lock.lock()
        if let cached = entries[url] { order.removeAll { $0 == url }; order.append(url); lock.unlock(); return cached }
        lock.unlock()
        let wav = try octaLoadAudio(url)
        let otURL = url.deletingPathExtension().appendingPathExtension("ot")
        let otSlices = (try? Data(contentsOf: otURL)).flatMap { try? OTFile.decode($0) }.map { settings in
            SliceImport.normalise(settings.slices.enumerated().map { Slice(id: $0 + 1, start: Int($1.start), end: Int($1.end)) }, total: wav.frameCount)
        }.flatMap { $0.isEmpty ? nil : $0 }
        let source = OctaSamplerSource(url: url, wav: wav, mono: wav.monoPreview(), otSlices: otSlices)
        lock.lock(); defer { lock.unlock() }
        entries[url] = source; order.append(url)
        while order.count > OctaSamplerConfig.sourceCacheSize { entries[order.removeFirst()] = nil }
        return source
    }
    /// Every source the blocks use, keyed by URL, as the renderer wants them.
    func sources(for blocks: [OctaChainBlock]) throws -> [URL: WAVFile] {
        var result: [URL: WAVFile] = [:]
        for url in Set(blocks.map(\.source)) {
            guard FileManager.default.fileExists(atPath: url.path) else { throw OctaChainError.missingSource(url.lastPathComponent) }
            result[url] = try source(url).wav
        }
        return result
    }
}

/// Plays a slice or the rendered chain through the Mac's default output, apart from the USB monitoring lanes.
final class OctaAuditioner: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var onFinish: (() -> Void)?
    var isPlaying: Bool { player?.isPlaying == true }
    /// Seconds into what is playing; nil when stopped.
    var position: TimeInterval? { isPlaying ? player?.currentTime : nil }

    func play(_ wav: WAVFile) {
        stop()
        player = try? AVAudioPlayer(data: wav.serialized())
        player?.delegate = self
        player?.play()
    }
    func stop() { player?.stop(); player = nil }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === self.player else { return }
        self.player = nil; onFinish?()
    }
}

/// Probes the card the arranger uses (`OctaCardPaths`): mounted as a volume, set present, listable, writable.
func octaProbeCard() -> OctaCardProbe {
    let fileManager = FileManager.default, volume = OctaCardPaths.cardVolume
    var probe = OctaCardProbe()
    let values = try? volume.resourceValues(forKeys: [.isVolumeKey, .volumeIsReadOnlyKey])
    probe.mounted = values?.isVolume == true
    // Runs every few seconds: look for the set again only when the card comes or goes.
    if OctaCardPaths.lastProbeMounted != probe.mounted { OctaCardPaths.lastProbeMounted = probe.mounted; OctaCardPaths.discoverSetName() }
    let audio = volume.appendingPathComponent(OctaCardPaths.currentSetName).appendingPathComponent("AUDIO")
    guard probe.mounted else { return probe }
    var isFolder: ObjCBool = false
    probe.setFound = fileManager.fileExists(atPath: audio.path, isDirectory: &isFolder) && isFolder.boolValue
    probe.listable = probe.setFound && (try? fileManager.contentsOfDirectory(atPath: audio.path)) != nil
    probe.writable = probe.listable && values?.volumeIsReadOnly != true && fileManager.isWritableFile(atPath: audio.path)
    return probe
}

/// Audio files under `root`, relative paths sorted by name; AppleDouble `._` files and packages skipped.
func octaScanAudio(root: URL) -> [String] {
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    let base = root.standardizedFileURL.path.count + 1
    var paths: [String] = []
    for case let url as URL in walker where OctaSamplerConfig.browsableExtensions.contains(url.pathExtension.lowercased()) && !url.lastPathComponent.hasPrefix("._") {
        paths.append(String(url.standardizedFileURL.path.dropFirst(base)))
    }
    return paths.sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
}

/// A written, verified WAV + .ot pair.
struct OctaWrittenPair {
    var wav: URL
    var ot: URL
    var lengths: [Int]
    var summary: String
}

/// Renders the chain part by part (64 slices each), writes every pair into `folder` under free names, then reads each pair
/// back from disk and verifies it. A pair that fails verification is removed again, so no broken pair is left behind.
/// - Parameters: blocks: the whole chain; base: wanted file name; bpm: .ot tempo; taken: extra name check (the card).
func octaWriteChain(_ blocks: [OctaChainBlock], cache: OctaSourceCache, base: String, bpm: Double, folder: URL,
                    taken: (String) -> Bool = { _ in false }) throws -> [OctaWrittenPair] {
    guard !blocks.isEmpty else { throw OctaChainError.empty }
    let sources = try cache.sources(for: blocks)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let parts = octaChainParts(count: blocks.count)
    let exists = { (name: String) in ["wav", "ot"].contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(name).\($0)").path) } }
    let names = octaFreePartNames(base: base, parts: parts.count) { exists($0) || taken($0) }
    var written: [OctaWrittenPair] = []
    for (range, name) in zip(parts, names) {
        let part = try octaRenderChainPart(Array(blocks[range]), sources: sources, bpm: bpm)
        let urls = try OctatrackExport.write(part.result, to: folder, baseName: name)
        do {
            let summary = try octaVerifyChainPair(wav: Data(contentsOf: urls[0]), ot: Data(contentsOf: urls[1]), lengths: part.lengths)
            written.append(OctaWrittenPair(wav: urls[0], ot: urls[1], lengths: part.lengths, summary: summary))
        } catch {
            urls.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
    }
    return written
}

/// Renders and verifies in a staging folder, copies each pair to the card through the arranger's store (card first, then
/// the Mac mirror, logged), and verifies the card copies byte by byte against the boundaries.
/// - Returns: one status line per pair.
func octaSendChain(_ blocks: [OctaChainBlock], cache: OctaSourceCache, base: String, bpm: Double) throws -> [String] {
    let store = OctaCardStore()
    guard store.isCard, OctaCardState(octaProbeCard()).canSend else { throw OctaCardStore.Failure.readOnly }
    let destination = store.setRoot.appendingPathComponent(OctaSamplerConfig.cardFolder)
    let onCard = { (name: String) in ["wav", "ot"].contains { FileManager.default.fileExists(atPath: destination.appendingPathComponent("\(name).\($0)").path) } }
    let staging = FileManager.default.temporaryDirectory.appendingPathComponent("octa-sampler-send-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: staging) }
    let pairs = try octaWriteChain(blocks, cache: cache, base: base, bpm: bpm, folder: staging, taken: onCard)
    return try pairs.map { pair in
        try store.sendPair(wav: pair.wav, ot: pair.ot, to: OctaSamplerConfig.cardFolder)
        let cardWAV = destination.appendingPathComponent(pair.wav.lastPathComponent), cardOT = destination.appendingPathComponent(pair.ot.lastPathComponent)
        let summary = try octaVerifyChainPair(wav: Data(contentsOf: cardWAV), ot: Data(contentsOf: cardOT), lengths: pair.lengths)
        return "\(pair.wav.deletingPathExtension().lastPathComponent) → CARD \(OctaSamplerConfig.cardFolder) · \(summary)"
    }
}
