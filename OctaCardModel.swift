import Foundation

// Octatrack card arranger: pure rules, no file system access (OctaCardStore does the I/O).

/// Audio header facts read from a WAV or AIFF file.
struct OctaSampleInfo: Equatable {
    var channels: Int
    var sampleRate: Int
    var bits: Int
    var frames: Int
    var seconds: Double { sampleRate > 0 ? Double(frames) / Double(sampleRate) : 0 }
}

/// Reads the format and length of a PCM WAV (RIFF) or AIFF / AIFC file from its first bytes.
/// - Parameter data: the file's header; 64 KB covers every chunk layout seen on the card.
/// - Returns: nil when the file is not PCM WAV / AIFF.
func octaSampleInfo(_ data: Data) -> OctaSampleInfo? {
    let bytes = [UInt8](data)
    guard bytes.count >= 12 else { return nil }
    let tag = { (offset: Int) in String(bytes: bytes[offset..<offset + 4], encoding: .ascii) ?? "" }
    func le(_ offset: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) } }
    func be(_ offset: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 << 8 | Int(bytes[offset + $1]) } }
    let isWAV = tag(0) == "RIFF" && tag(8) == "WAVE", isAIFF = tag(0) == "FORM" && (tag(8) == "AIFF" || tag(8) == "AIFC")
    guard isWAV || isAIFF else { return nil }
    var info: OctaSampleInfo?, dataBytes: Int?, offset = 12
    while offset + 8 <= bytes.count {
        let id = tag(offset), size = isWAV ? le(offset + 4, 4) : be(offset + 4, 4), body = offset + 8
        if isWAV, id == "fmt ", body + 16 <= bytes.count {
            info = OctaSampleInfo(channels: le(body + 2, 2), sampleRate: le(body + 4, 4), bits: le(body + 14, 2), frames: 0)
        } else if isWAV, id == "data" {
            dataBytes = size; break
        } else if isAIFF, id == "COMM", body + 18 <= bytes.count {
            // Sample rate is an 80-bit extended float: exponent then a 64-bit mantissa; whole rates fit in the top 32 bits.
            let exponent = be(body + 8, 2) - 16383 - 31, mantissa = be(body + 10, 4)
            info = OctaSampleInfo(channels: be(body, 2), sampleRate: exponent >= 0 ? mantissa << exponent : mantissa >> -exponent,
                                  bits: be(body + 6, 2), frames: be(body + 2, 4))
        } else if isAIFF, id == "SSND" { break }
        offset = body + size + (size & 1)
    }
    guard var result = info, result.channels > 0, result.bits > 0 else { return nil }
    if let dataBytes { result.frames = dataBytes / (result.channels * result.bits / 8) }
    return result
}

/// How well a sample suits the Octatrack (manual: WAV/AIFF, 16/24-bit, mono/stereo, plays at 44.1 kHz).
enum OctaCompatibility: Equatable {
    case ready
    /// Plays, but at the wrong speed and pitch: the Octatrack does not resample.
    case wrongRate(Int)
    case unsupported(String)
    var label: String {
        switch self {
        case .ready: return "OK"
        case let .wrongRate(rate): return "\(Double(rate) / 1000)K"
        case let .unsupported(reason): return reason
        }
    }
    static func of(_ info: OctaSampleInfo?) -> OctaCompatibility {
        guard let info else { return .unsupported("NOT PCM") }
        guard [16, 24].contains(info.bits) else { return .unsupported("\(info.bits)-BIT") }
        guard info.channels <= 2 else { return .unsupported("\(info.channels) CH") }
        return info.sampleRate == 44_100 ? .ready : .wrongRate(info.sampleRate)
    }
}

/// Tempo from the library's BPM-first loop names (`128_…`, `070_HT_…`).
func octaNameBPM(_ name: String) -> Int? {
    let digits = name.prefix(4)
    guard digits.count == 4, digits.last == "_", let bpm = Int(digits.dropLast()), (40...300).contains(bpm) else { return nil }
    return bpm
}

/// Characters the card's FAT file system and the Octatrack's screens both accept in a new name.
func octaValidName(_ name: String) -> Bool {
    let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
    return !name.isEmpty && name.count <= 120 && !name.hasPrefix(".") && name.rangeOfCharacter(from: forbidden) == nil
        && name.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 }
}

/// One `[SAMPLE]` slot of a project file that points at a sample.
struct OctaSlotReference: Equatable {
    var type: String
    var slot: Int
    /// As stored: relative to the project folder, e.g. `../AUDIO/LOOPS/128_DRM.wav`.
    var path: String
}

/// The sample slots of a `project.work` / `project.strd` INI text that have a PATH.
func octaSlotReferences(in text: String) -> [OctaSlotReference] {
    var references: [OctaSlotReference] = [], type = "", slot = 0, inSample = false
    for line in text.components(separatedBy: .newlines) {
        if line.hasPrefix("[") { inSample = line == "[SAMPLE]"; type = ""; slot = 0; continue }
        guard inSample else { continue }
        if line.hasPrefix("TYPE=") { type = String(line.dropFirst(5)) }
        else if line.hasPrefix("SLOT=") { slot = Int(line.dropFirst(5)) ?? 0 }
        else if line.hasPrefix("PATH="), line.count > 5 { references.append(.init(type: type, slot: slot, path: String(line.dropFirst(5)))) }
    }
    return references
}

/// Rewrites every PATH that points at a moved sample, keeping all other bytes and the file's line endings.
/// - Parameters:
///   - text: project file contents.
///   - old: the sample's previous path as the project stores it.
///   - new: its new path in the same form.
/// - Returns: the new text and how many slots changed.
func octaRewriteSlotPaths(_ text: String, from old: String, to new: String) -> (text: String, count: Int) {
    let ending = text.contains("\r\n") ? "\r\n" : "\n"
    var count = 0
    let lines = text.components(separatedBy: ending).map { line -> String in
        guard line == "PATH=" + old else { return line }
        count += 1; return "PATH=" + new
    }
    return (lines.joined(separator: ending), count)
}

/// Path of a sample relative to a project folder inside the same set: `../AUDIO/…` for set audio, a bare name for project audio.
/// - Parameters:
///   - sample: the sample's path relative to the set root, e.g. `AUDIO/LOOPS/x.wav`.
///   - project: the project folder's name.
func octaProjectRelativePath(sample: String, project: String) -> String {
    let prefix = project + "/"
    return sample.hasPrefix(prefix) ? String(sample.dropFirst(prefix.count)) : "../" + sample
}

/// Offline checks for the self-test.
/// - Returns: the PASS line.
func octaCardSelfTest() -> String {
    var wav = Data("RIFF".utf8) + Data([0, 0, 0, 0]) + Data("WAVEfmt ".utf8) + Data([16, 0, 0, 0, 1, 0, 2, 0])
    wav += Data([0x44, 0xAC, 0, 0]) + Data([0, 0, 0, 0, 6, 0, 24, 0]) + Data("data".utf8) + Data([0x60, 0x09, 0, 0])
    precondition(octaSampleInfo(wav) == OctaSampleInfo(channels: 2, sampleRate: 44_100, bits: 24, frames: 400), "WAV header")
    var aiff = Data("FORM".utf8) + Data([0, 0, 0, 0]) + Data("AIFFCOMM".utf8) + Data([0, 0, 0, 18, 0, 1, 0, 0, 0x03, 0xE8, 0, 16])
    aiff += Data([0x40, 0x0E, 0xBB, 0x80, 0, 0, 0, 0, 0, 0])
    precondition(octaSampleInfo(aiff) == OctaSampleInfo(channels: 1, sampleRate: 48_000, bits: 16, frames: 1000), "AIFF header")
    precondition(OctaCompatibility.of(octaSampleInfo(aiff)) == .wrongRate(48_000) && OctaCompatibility.of(octaSampleInfo(wav)) == .ready)
    precondition(OctaCompatibility.of(OctaSampleInfo(channels: 1, sampleRate: 44_100, bits: 32, frames: 1)) == .unsupported("32-BIT"))
    precondition(octaNameBPM("128_DRM_LOOP.wav") == 128 && octaNameBPM("BD_808.wav") == nil && octaNameBPM("12_x.wav") == nil)
    precondition(octaValidName("128_DRM A.wav") && !octaValidName("a/b.wav") && !octaValidName("._x.wav") && !octaValidName("שלום.wav"))
    let project = "[SAMPLE]\r\nTYPE=FLEX\r\nSLOT=3\r\nPATH=../AUDIO/a.wav\r\n[/SAMPLE]\r\n[SAMPLE]\r\nTYPE=STATIC\r\nSLOT=9\r\nPATH=../AUDIO/a.wav\r\n[SAMPLE]\r\nSLOT=4\r\nPATH=\r\n"
    precondition(octaSlotReferences(in: project) == [.init(type: "FLEX", slot: 3, path: "../AUDIO/a.wav"), .init(type: "STATIC", slot: 9, path: "../AUDIO/a.wav")])
    let rewritten = octaRewriteSlotPaths(project, from: "../AUDIO/a.wav", to: "../AUDIO/LOOPS/b.wav")
    precondition(rewritten.count == 2 && rewritten.text.contains("PATH=../AUDIO/LOOPS/b.wav\r\n") && !rewritten.text.contains("a.wav"))
    precondition(octaProjectRelativePath(sample: "AUDIO/x.wav", project: "P1") == "../AUDIO/x.wav")
    precondition(octaProjectRelativePath(sample: "P1/x.wav", project: "P1") == "x.wav")
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("octa-set-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: temp) }
    precondition(octaCardFindSet(in: temp, preferred: nil) == nil, "no card, no set")
    for folder in ["ZED/AUDIO", "LIVE/LIVE MASTER", "NOTASET", "_x/AUDIO"] {
        try? FileManager.default.createDirectory(at: temp.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    FileManager.default.createFile(atPath: temp.appendingPathComponent("LIVE/LIVE MASTER/project.work").path, contents: Data())
    FileManager.default.createFile(atPath: temp.appendingPathComponent("MODWERK0.SET").path, contents: Data())
    precondition(octaCardFindSet(in: temp, preferred: nil) == "LIVE" && octaCardFindSet(in: temp, preferred: "ZED") == "ZED", "set discovery")
    precondition(octaCardFindSet(in: temp, preferred: "GONE") == "LIVE" && octaCardFindSet(in: temp, preferred: "NOTASET") == "LIVE", "set discovery fallback")
    precondition(octaCardFindSet(in: temp, preferred: "_x") == "LIVE", "arranger folder is never a set")
    return "PASS: Octatrack card: WAV/AIFF headers, 44.1k/16-24 bit check, BPM names, FAT-safe names, project slot paths rewritten in place, set found on the card"
}
