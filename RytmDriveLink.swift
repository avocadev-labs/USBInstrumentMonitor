import Cocoa
import CoreMIDI

/// Why a +Drive read did not happen.
enum RytmDriveError: LocalizedError, Equatable {
    case disconnected, transferOpen, notRytm, cancelled, badFile
    case timeout(String), refused(String)
    var errorDescription: String? {
        switch self {
        case .disconnected: return "Rytm MIDI is disconnected."
        case .transferOpen: return "Elektron Transfer is open and owns the +Drive connection. Quit Transfer, then REFRESH."
        case .notRytm: return "The device on the Rytm MIDI port did not answer as an Analog Rytm MKII."
        case .cancelled: return "Cancelled."
        case .badFile: return "The Rytm sent a sample file this app cannot read."
        case .timeout(let what): return "The Rytm did not answer (\(what)). Check the USB cable, then REFRESH."
        case .refused(let what): return "The Rytm refused: \(what)."
        }
    }
}

/// Reads the Rytm's +Drive over USB-MIDI with the Elektron transfer protocol (`RytmDrive`): file names for the project's
/// sample slots, folder listings, and the samples' own PCM. One request at a time on a private serial queue, its own CoreMIDI
/// client, never while Elektron Transfer runs. Read-only: no command that writes, renames or deletes exists in this file.
final class RytmDriveLink {
    static let transferBundleID = "se.elektron.OverbridgeTransfer"
    /// Downloaded samples as WAV, named by +Drive hash and size, so a file is read from the Rytm once.
    static let cacheFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("USB Instrument Monitor/Rytm Drive", isDirectory: true)

    private let queue = DispatchQueue(label: "local.monitor.rytm-drive")
    private var client = MIDIClientRef(), input = MIDIPortRef(), output = MIDIPortRef()
    private var source = MIDIEndpointRef(), destination = MIDIEndpointRef()
    private let lock = NSLock()
    private var assembler = SysExAssembler()
    private var waiting: (sequence: UInt16, command: RytmDrive.Command, signal: DispatchSemaphore)?
    private var answer: [UInt8]?
    private var sequence: UInt16 = 0
    private var verified = false
    private var generation = 0
    /// +Drive paths by slot key (`key(hash:size:)`); "" = the Rytm knows no file for it. Main thread only.
    private(set) var paths: [String: String] = [:]

    init() {
        MIDIClientCreate("Rytm Drive" as CFString, nil, nil, &client)
        MIDIOutputPortCreate(client, "Drive requests" as CFString, &output)
        MIDIInputPortCreateWithBlock(client, "Drive replies" as CFString, &input) { [weak self] list, _ in self?.receive(list) }
    }
    deinit { if source != 0 { MIDIPortDisconnectSource(input, source) }; MIDIPortDispose(input); MIDIPortDispose(output); MIDIClientDispose(client) }

    /// Key shared by a slot (hash, slot size − 16) and a listed file (hash, size).
    static func key(hash: UInt32, size: Int) -> String { String(format: "%08X-%d", hash, size) }
    static func key(_ slot: RytmSampleSlot) -> String { key(hash: slot.driveHash, size: slot.driveFileSize) }
    func path(for slot: RytmSampleSlot) -> String? { paths[Self.key(slot)].flatMap { $0.isEmpty ? nil : $0 } }
    static func cachedFile(key: String) -> URL { cacheFolder.appendingPathComponent(key + ".wav") }

    // MARK: Operations (completion on the main thread)

    /// Resolves the +Drive file of every slot not resolved yet (one path-from-hash request each).
    func resolveNames(_ slots: [RytmSampleSlot], progress: @escaping (Int, Int) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        let missing = slots.filter { paths[Self.key($0)] == nil }
        guard !missing.isEmpty else { completion(.success(())); return }
        run(completion: completion) { [self] in
            for (index, slot) in missing.enumerated() {
                let reply = try call(.pathFromHash, RytmDrive.bigEndian(slot.driveHash) + RytmDrive.bigEndian(UInt32(slot.driveFileSize)), timeout: 3)
                let path = reply[5] != 0 ? RytmDrive.string(reply, at: 14).0 : ""
                DispatchQueue.main.async { self.paths[Self.key(slot)] = path; progress(index + 1, missing.count) }
            }
        }
    }
    /// Lists one +Drive folder ("/" = root).
    func list(_ folder: String, completion: @escaping (Result<[RytmDriveEntry], Error>) -> Void) {
        run(completion: completion) { [self] in
            let entries = RytmDrive.parseListing(try call(.list, RytmDrive.pathArgument(folder), timeout: 3), folder: folder)
            return entries.sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
        }
    }
    /// The sample at `path` as a cached WAV (downloaded once per hash and size).
    /// - Parameters: key: `key(hash:size:)` of the file; progress: 0…1 while downloading.
    func sample(path: String, key: String, progress: @escaping (Double) -> Void, completion: @escaping (Result<URL, Error>) -> Void) {
        let target = Self.cachedFile(key: key)
        if FileManager.default.fileExists(atPath: target.path) { completion(.success(target)); return }
        let started = currentGeneration
        run(completion: completion) { [self] in
            let opened = try call(.openRead, RytmDrive.pathArgument(path))
            guard opened[5] != 0, let id = RytmDrive.uint32(opened, at: 6), let size = RytmDrive.uint32(opened, at: 10) else { throw RytmDriveError.refused("open \(path)") }
            defer { _ = try? call(.closeRead, RytmDrive.bigEndian(id), timeout: 2) }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(Int(size))
            while bytes.count < Int(size) {
                guard currentGeneration == started else { throw RytmDriveError.cancelled }
                let length = UInt32(min(RytmDrive.blockSize, Int(size) - bytes.count))
                let block = try retrying { try call(.readBlock, RytmDrive.bigEndian(id) + RytmDrive.bigEndian(length) + RytmDrive.bigEndian(UInt32(bytes.count))) }
                guard block[5] != 0, block.count > 22 else { throw RytmDriveError.refused("read \(path)") }
                bytes += block[22...]
                let done = Double(bytes.count) / Double(size)
                DispatchQueue.main.async { progress(done) }
            }
            guard let audio = RytmDrive.parseSampleFile(Array(bytes.prefix(Int(size)))), audio.frames > 0 else { throw RytmDriveError.badFile }
            try FileManager.default.createDirectory(at: Self.cacheFolder, withIntermediateDirectories: true)
            try audio.wav().write(to: target, options: .atomic)
            return target
        }
    }
    /// Drops every known slot name, so the next refresh asks the Rytm again (after files were added or renamed).
    func forgetPaths() { paths.removeAll() }
    /// Stops a running download at its next block; listings and names are short and finish.
    func cancelDownloads() { lock.lock(); generation += 1; lock.unlock() }

    // MARK: Request machinery

    private var currentGeneration: Int { lock.lock(); defer { lock.unlock() }; return generation }
    /// Runs `work` on the serial queue after the connection checks; the result comes back on the main thread.
    private func run<T>(completion: @escaping (Result<T, Error>) -> Void, _ work: @escaping () throws -> T) {
        let transferOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.transferBundleID).isEmpty
        queue.async { [self] in
            let result = Result { () throws -> T in
                if transferOpen { throw RytmDriveError.transferOpen }
                try connectAndVerify()
                return try work()
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    private func retrying<T>(_ attempt: () throws -> T) throws -> T {
        for _ in 0..<2 { if let value = try? attempt() { return value } }
        return try attempt()
    }
    private func connectAndVerify() throws {
        let named = { (endpoint: MIDIEndpointRef) -> Bool in
            var name: Unmanaged<CFString>?
            guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let value = name?.takeRetainedValue() else { return false }
            return (value as String).lowercased().contains("rytm")
        }
        let next = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.first(where: named) ?? 0
        destination = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }.first(where: named) ?? 0
        if next != source {
            if source != 0 { MIDIPortDisconnectSource(input, source) }
            source = next; verified = false
            if source != 0 { MIDIPortConnectSource(input, source, nil) }
        }
        guard source != 0, destination != 0 else { throw RytmDriveError.disconnected }
        guard !verified else { return }
        guard try call(.ping, [], timeout: 2)[5] == RytmDrive.rytmMKIIId else { throw RytmDriveError.notRytm }
        verified = true
    }
    /// Sends one request and waits for its reply (matched by echoed sequence and command). Queue only.
    private func call(_ command: RytmDrive.Command, _ arguments: [UInt8], timeout: TimeInterval = 5) throws -> [UInt8] {
        let signal = DispatchSemaphore(value: 0)
        lock.lock(); sequence &+= 1; let number = sequence; waiting = (number, command, signal); answer = nil; lock.unlock()
        guard sendMIDIBytes(RytmDrive.request(sequence: number, command, arguments), port: output, to: destination) else {
            lock.lock(); waiting = nil; lock.unlock(); throw RytmDriveError.disconnected
        }
        let arrived = signal.wait(timeout: .now() + timeout) == .success
        lock.lock(); defer { waiting = nil; lock.unlock() }
        guard arrived, let reply = answer else { throw RytmDriveError.timeout(String(describing: command)) }
        return reply
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        lock.lock(); defer { lock.unlock() }
        consumeMIDIPackets(list) { byte, _ in
            guard let message = assembler.receive(byte), let wanted = waiting,
                  let reply = RytmDrive.reply(message, sequence: wanted.sequence, wanted.command) else { return }
            answer = reply; waiting = nil; wanted.signal.signal()
        }
    }
}
