import Foundation

/// Elektron's USB-MIDI file transfer protocol (SysEx product 0x10), the one Elektron Transfer and Elektroid use for the +Drive.
/// Written from the protocol description, not from Elektroid's GPL code. Measured on the user's Rytm MKII (OS 1.73),
/// 2026-10-31: ping id 16, listing, path-from-hash and file reads work over the class-compliant MIDI port while
/// Overbridge streams audio. Only the read commands below are ever built; nothing here writes, renames or deletes.
enum RytmDrive {
    static let header: [UInt8] = [0xF0, 0x00, 0x20, 0x3C, 0x10, 0x00]
    /// Read commands used by the app (replies carry `command | 0x80`).
    enum Command: UInt8 {
        case ping = 0x01, list = 0x10, pathFromHash = 0x23, openRead = 0x30, closeRead = 0x31, readBlock = 0x32
    }
    /// The Rytm MKII's id in the ping reply (the MKI is 8).
    static let rytmMKIIId: UInt8 = 16
    /// Bytes per read block, as Transfer uses.
    static let blockSize = 0x2000
    /// A sample file starts with this header, then 16-bit big-endian PCM.
    static let fileHeaderSize = 64
    /// Settings slot size − listed +Drive file size (measured: 38 of 38 slots).
    static let slotSizeExtra = 16

    /// 7-bit packing: each group of up to 7 bytes is preceded by one byte holding their top bits (first byte → bit 6).
    static func encode7(_ raw: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(raw.count + raw.count / 7 + 1)
        for start in stride(from: 0, to: raw.count, by: 7) {
            let group = raw[start..<min(start + 7, raw.count)]
            var high: UInt8 = 0
            for (index, byte) in group.enumerated() where byte & 0x80 != 0 { high |= 1 << (6 - index) }
            out.append(high); out += group.map { $0 & 0x7F }
        }
        return out
    }
    static func decode7(_ packed: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(packed.count)
        var index = packed.startIndex
        while index < packed.endIndex {
            let high = packed[index]
            for offset in 1..<8 where index + offset < packed.endIndex {
                out.append(packed[index + offset] | ((high >> (7 - offset)) & 1) << 7)
            }
            index += 8
        }
        return out
    }
    /// One request message: `[seq hi, seq lo, 0, 0, command, args…]`, 7-bit packed.
    static func request(sequence: UInt16, _ command: Command, _ arguments: [UInt8] = []) -> [UInt8] {
        header + encode7([UInt8(sequence >> 8), UInt8(sequence & 0xFF), 0, 0, command.rawValue] + arguments) + [0xF7]
    }
    /// The decoded reply when `message` answers `command` sent with `sequence`; nil for any other SysEx.
    /// Reply layout: `[its seq (2), echoed seq (2), command | 0x80, status, …]`.
    static func reply(_ message: [UInt8], sequence: UInt16, _ command: Command) -> [UInt8]? {
        guard message.count > header.count + 1, Array(message.prefix(header.count)) == header, message.last == 0xF7 else { return nil }
        let decoded = decode7(message[header.count..<(message.count - 1)])
        guard decoded.count > 5, decoded[2] == UInt8(sequence >> 8), decoded[3] == UInt8(sequence & 0xFF),
              decoded[4] == command.rawValue | 0x80 else { return nil }
        return decoded
    }
    static func bigEndian(_ value: UInt32) -> [UInt8] { [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, bytes.count >= offset + 4 else { return nil }
        return bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    /// A NUL-terminated path argument. The +Drive uses CP1252; plain ASCII covers the names seen so far.
    static func pathArgument(_ path: String) -> [UInt8] { Array((path.data(using: .windowsCP1252) ?? Data(path.utf8))) + [0] }
    static func string(_ bytes: [UInt8], at offset: Int) -> (String, next: Int) {
        var end = offset
        while end < bytes.count && bytes[end] != 0 { end += 1 }
        let slice = Data(bytes[min(offset, end)..<end])
        return (String(data: slice, encoding: .windowsCP1252) ?? String(decoding: slice, as: UTF8.self), end + 1)
    }
    /// Directory listing reply → entries: `hash u32, size u32, write-protect u8, type u8 ('D' / 'F'), name\0`, repeated from byte 5.
    static func parseListing(_ reply: [UInt8], folder: String) -> [RytmDriveEntry] {
        var entries: [RytmDriveEntry] = [], offset = 5
        while offset + 10 <= reply.count, let hash = uint32(reply, at: offset), let size = uint32(reply, at: offset + 4) {
            let (name, next) = string(reply, at: offset + 10)
            if !name.isEmpty {
                entries.append(RytmDriveEntry(path: (folder == "/" ? "" : folder) + "/" + name, name: name, hash: hash,
                                              size: Int(size), isFolder: reply[offset + 9] == 0x44, protected: reply[offset + 8] != 0))
            }
            offset = next
        }
        return entries
    }
    /// A downloaded sample file: 64-byte header (`type, stereo, -, -, size u32, rate u32, loop start u32, loop end u32, loop type`),
    /// then signed 16-bit big-endian PCM, interleaved when stereo.
    static func parseSampleFile(_ bytes: [UInt8]) -> RytmDriveAudio? {
        guard bytes.count >= fileHeaderSize, let rate = uint32(bytes, at: 8), rate > 0 else { return nil }
        let channels = bytes[1] == 0 ? 1 : 2
        let pcm = bytes[fileHeaderSize...]
        var samples = [Int16](repeating: 0, count: pcm.count / 2)
        var index = pcm.startIndex
        for sample in samples.indices { samples[sample] = Int16(bitPattern: UInt16(pcm[index]) << 8 | UInt16(pcm[index + 1])); index += 2 }
        return RytmDriveAudio(sampleRate: Int(rate), channels: channels, samples: samples,
                              loopStart: Int(uint32(bytes, at: 12) ?? 0), loopEnd: Int(uint32(bytes, at: 16) ?? 0),
                              loops: bytes[20] != 0x7F)
    }
}

/// One file or folder on the Rytm's +Drive.
struct RytmDriveEntry: Equatable {
    let path: String
    let name: String
    /// File hash and listed size (header included), the key a project slot stores; 0 for folders.
    let hash: UInt32
    let size: Int
    let isFolder: Bool
    /// Write-protected (factory content).
    let protected: Bool
    /// Seconds at 48 kHz, 16-bit mono (from the listed size).
    var seconds: Double { Double(max(0, size - RytmDrive.fileHeaderSize)) / 96_000 }
}

/// A sample read from the +Drive: the machine's own PCM, as stored.
struct RytmDriveAudio {
    let sampleRate: Int
    let channels: Int
    let samples: [Int16]
    let loopStart: Int, loopEnd: Int
    let loops: Bool
    var frames: Int { samples.count / channels }
    /// Little-endian 16-bit WAV of the same samples (cache file for drawing and Mac preview).
    func wav() -> Data {
        var data = Data()
        func append32(_ value: Int) { var v = UInt32(value).littleEndian; data.append(Data(bytes: &v, count: 4)) }
        func append16(_ value: Int) { var v = UInt16(value).littleEndian; data.append(Data(bytes: &v, count: 2)) }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append32(36 + bytes); data.append(contentsOf: Array("WAVEfmt ".utf8))
        append32(16); append16(1); append16(channels); append32(sampleRate); append32(sampleRate * channels * 2); append16(channels * 2); append16(16)
        data.append(contentsOf: Array("data".utf8)); append32(bytes)
        samples.withUnsafeBufferPointer { buffer in
            for sample in buffer { var v = sample.littleEndian; data.append(Data(bytes: &v, count: 2)) }
        }
        return data
    }
}

/// Protocol self-test: packing round trip, request bytes, reply matching, listing and sample-file parsing. Sends nothing.
/// - Returns: the PASS line.
func rytmDriveSelfTest() -> String {
    let raw: [UInt8] = [0x00, 0x2A, 0, 0, 0x30, 0xFF, 0x80, 0x7F, 0x01]
    precondition(RytmDrive.decode7(RytmDrive.encode7(raw)[...]) == raw, "7-bit round trip")
    precondition(RytmDrive.encode7([0x80, 1]) == [0x40, 0x00, 0x01], "first byte's MSB goes to bit 6")
    let ping = RytmDrive.request(sequence: 1, .ping)
    precondition(ping == [0xF0, 0x00, 0x20, 0x3C, 0x10, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x01, 0xF7], "ping request bytes")
    // Reply to seq 1 / ping as the Rytm sent it (its seq 0x2A, id 16).
    let answer = RytmDrive.header + RytmDrive.encode7([0x00, 0x2A, 0x00, 0x01, 0x81, 0x10]) + [0xF7]
    precondition(RytmDrive.reply(answer, sequence: 1, .ping)?[5] == RytmDrive.rytmMKIIId, "ping reply matched")
    precondition(RytmDrive.reply(answer, sequence: 2, .ping) == nil && RytmDrive.reply(answer, sequence: 1, .list) == nil, "other seq / command ignored")
    let listing: [UInt8] = [0, 0, 0, 0, 0x90] + RytmDrive.bigEndian(0xE8A6DA37) + RytmDrive.bigEndian(10304) + [0, 0x46] + Array("REC0004".utf8) + [0]
        + [0, 0, 0, 0, 0, 0, 0, 0, 1, 0x44] + Array("factory".utf8) + [0]
    let entries = RytmDrive.parseListing(listing, folder: "/recorded")
    precondition(entries.count == 2 && entries[0] == RytmDriveEntry(path: "/recorded/REC0004", name: "REC0004", hash: 0xE8A6DA37, size: 10304, isFolder: false, protected: false)
                 && entries[1].isFolder && entries[1].protected, "listing entries")
    // Header measured on REC0004: mono, 0x2800 PCM bytes, 48 000 Hz, no loop; then big-endian PCM.
    var file = [UInt8](repeating: 0, count: 64)
    file.replaceSubrange(4..<12, with: RytmDrive.bigEndian(4) + RytmDrive.bigEndian(48_000)); file[20] = 0x7F
    file += [0x7F, 0xFF, 0x80, 0x00]
    guard let audio = RytmDrive.parseSampleFile(file) else { preconditionFailure("sample file parses") }
    precondition(audio.samples == [32767, -32768] && audio.channels == 1 && audio.sampleRate == 48_000 && !audio.loops, "big-endian PCM, mono, no loop")
    precondition(audio.wav().count == 44 + 4, "WAV cache file")
    return "PASS: Rytm +Drive protocol (SysEx 0x10): 7-bit packing, ping / list / read replies, 64-byte sample header, big-endian PCM → WAV"
}
