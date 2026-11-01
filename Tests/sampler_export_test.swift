import Foundation

// Integration test for the Octatrack SAMPLER export, on real audio files: builds a chain from several sources in mixed
// formats, exports through the same functions the EXPORT / SEND keys call, and checks every pair with the Slicer's
// independent ot-tools-io validator (otcheck). Usage: sampler-export-test <otcheck> <out dir> <audio files…>

let arguments = CommandLine.arguments
guard arguments.count >= 5 else { print("usage: sampler-export-test <otcheck> <out dir> <audio files…>"); exit(2) }
let otcheck = URL(fileURLWithPath: arguments[1]), out = URL(fileURLWithPath: arguments[2])
let files = arguments[3...].map { URL(fileURLWithPath: $0) }
let fileManager = FileManager.default

func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL: \(message)"); exit(1) }
}

/// Runs otcheck; returns its exit code and the slice boundaries it parsed itself.
func validate(_ ot: URL) -> (code: Int32, slices: [(Int, Int)], output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = otcheck; process.arguments = [ot.path]; process.standardOutput = pipe
    try! process.run(); process.waitUntilExit()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let slices = output.split(separator: "\n").compactMap { line -> (Int, Int)? in
        guard line.hasPrefix("  slice"), let range = line.split(separator: " ").dropFirst(2).first else { return nil }
        let bounds = range.components(separatedBy: "..").compactMap { Int($0) }
        return bounds.count == 2 ? (bounds[0], bounds[1]) : nil
    }
    return (process.terminationStatus, slices, output)
}

/// Checks one written pair independently of the app's own verifier: otcheck VALID, its slice table = cumulative lengths.
func checkPair(_ pair: OctaWrittenPair, expected lengths: [Int], label: String) {
    let result = validate(pair.ot)
    check(result.code == 0, "\(label): otcheck rejected \(pair.ot.lastPathComponent)\n\(result.output)")
    let boundaries = octaChainSlices(lengths: lengths).map { ($0.start, $0.end) }
    check(result.slices.count == boundaries.count && zip(result.slices, boundaries).allSatisfy { $0 == $1 },
          "\(label): otcheck slices \(result.slices) ≠ expected \(boundaries)")
    let wav = try! WAVFile.read(url: pair.wav)
    check(wav.format.sampleRate == 44_100 && [16, 24].contains(wav.format.bitsPerSample) && wav.format.channels <= 2 && wav.format.encoding == .pcm,
          "\(label): WAV format \(wav.format)")
    check(wav.frameCount == lengths.reduce(0, +), "\(label): WAV length")
    print("  \(pair.wav.lastPathComponent): \(pair.summary) · otcheck VALID")
}

try? fileManager.removeItem(at: out)
try! fileManager.createDirectory(at: out, withIntermediateDirectories: true)
let cache = OctaSourceCache()

// 1. A chain from every source: grid slices on even files, transient slices on odd ones, three per file at most.
var blocks: [OctaChainBlock] = []
for (index, url) in files.enumerated() {
    let source = try! cache.source(url)
    let slices = index % 2 == 0 ? octaGridSlices(total: source.wav.frameCount, count: 4)
        : octaAutoSlices(mono: source.mono, sampleRate: source.wav.format.sampleRate, sensitivity: 0.65)
    let format = source.wav.format
    print("source \(url.lastPathComponent): \(format.sampleRate) Hz \(format.bitsPerSample)-bit \(format.encoding) \(format.channels) ch, \(slices.count) slices")
    for slice in slices.prefix(3) {
        blocks.append(OctaChainBlock(source: url, slice: slice.id, start: slice.start, end: slice.end, sourceRate: format.sampleRate,
                                     peaks: octaPeaks(source.mono, range: slice.start..<slice.end, count: 40)))
    }
}
// Reorder across sources and duplicate one, as the chain strip would.
blocks = octaChainMoving(blocks, ids: [blocks.last!.id], to: 0)
blocks = octaChainDuplicating(blocks, ids: [blocks[2].id]).blocks
check(Set(blocks.map(\.source)).count == files.count, "chain uses every source")
let expected = blocks.map(\.exportFrames)
print("chain: \(blocks.count) blocks from \(files.count) files")

let first = try! octaWriteChain(blocks, cache: cache, base: "Multi Source Test", bpm: 124, folder: out)
check(first.count == 1 && first[0].wav.lastPathComponent == "Multi Source Test.wav", "one pair, requested name")
check(first[0].lengths == expected, "slice lengths preserved: \(first[0].lengths) vs \(expected)")
checkPair(first[0], expected: expected, label: "multi-source")

// Blocks whose source already matches the output format must be bit-exact copies.
let output = try! WAVFile.read(url: first[0].wav)
var offset = 0, exact = 0
for block in blocks {
    let source = try! cache.source(block.source).wav
    if source.format == output.format {
        check(source.slice(frames: block.start..<block.end).data == output.slice(frames: offset..<offset + block.frames).data, "bit-exact \(block.name)")
        exact += 1
    }
    // Converted slices (resampled, widened, decoded) must carry the source's level, not silence.
    let sourcePeak = octaPeaks(source.monoPreview(), range: block.start..<block.end, count: 1)[0]
    let outputPeak = octaPeaks(output.slice(frames: offset..<offset + block.exportFrames).monoPreview(), range: 0..<block.exportFrames, count: 1)[0]
    check(abs(sourcePeak - outputPeak) < max(0.05, sourcePeak * 0.15), "level of \(block.name) S\(block.slice): \(sourcePeak) → \(outputPeak)")
    offset += block.exportFrames
}
print("  \(exact) blocks bit-exact (source already 44.1 kHz \(output.format.bitsPerSample)-bit \(output.format.channels) ch), every slice keeps its peak level")

// 2. Same name again: written under a free name, the first pair untouched.
let before = try! Data(contentsOf: first[0].wav) + Data(contentsOf: first[0].ot)
let second = try! octaWriteChain(blocks, cache: cache, base: "Multi Source Test", bpm: 124, folder: out)
check(second[0].wav.lastPathComponent == "Multi Source Test_2.wav", "free name, got \(second[0].wav.lastPathComponent)")
check(try! Data(contentsOf: first[0].wav) + Data(contentsOf: first[0].ot) == before, "existing pair unchanged")
print("re-export: kept the existing pair, wrote \(second[0].wav.lastPathComponent)")

// 3. Over 64 slices: numbered pairs of 64 + rest, each valid.
var long: [OctaChainBlock] = []
while long.count < 70 { long += blocks.map { $0.copy() } }
long = Array(long.prefix(70))
let split = try! octaWriteChain(long, cache: cache, base: "LONG CHAIN", bpm: 124, folder: out)
check(split.map(\.wav.lastPathComponent) == ["LONG CHAIN_01.wav", "LONG CHAIN_02.wav"], "split names \(split.map(\.wav.lastPathComponent))")
check(split[0].lengths.count == 64 && split[1].lengths.count == 6, "64 + 6 slices")
for (pair, range) in zip(split, octaChainParts(count: long.count)) {
    check(pair.lengths == long[range].map(\.exportFrames), "split part lengths")
    checkPair(pair, expected: pair.lengths, label: "split")
}

// 4. Card copy through the arranger store, on a stand-in card folder (not the real card).
let card = out.appendingPathComponent("FAKE CARD/SET"), mirror = out.appendingPathComponent("FAKE MIRROR/SET")
try! fileManager.createDirectory(at: card.appendingPathComponent("AUDIO"), withIntermediateDirectories: true)
let store = OctaCardStore(setRoot: card, mirrorSet: mirror, isCard: true)
try! store.sendPair(wav: first[0].wav, ot: first[0].ot, to: OctaSamplerConfig.cardFolder)
let cardWAV = card.appendingPathComponent("\(OctaSamplerConfig.cardFolder)/Multi Source Test.wav")
let cardOT = cardWAV.deletingPathExtension().appendingPathExtension("ot")
_ = try! octaVerifyChainPair(wav: Data(contentsOf: cardWAV), ot: Data(contentsOf: cardOT), lengths: expected)
check(fileManager.fileExists(atPath: mirror.appendingPathComponent("\(OctaSamplerConfig.cardFolder)/Multi Source Test.ot").path), "mirror copy")
var refused = false
do { try store.sendPair(wav: first[0].wav, ot: first[0].ot, to: OctaSamplerConfig.cardFolder) } catch { refused = true }
check(refused, "second send of the same name refused")
print("card copy (stand-in folder): WAV + .ot copied together, verified on the destination, mirror updated, duplicate refused")
print("PASS: sampler export on \(files.count) real files")
