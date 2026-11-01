import AVFoundation
import Foundation

/// One recordable Rytm signal: a stereo pair or a mono voice output of the Overbridge device.
struct RytmRecorderTrack: Equatable {
    /// Shown in the recorder.
    let name: String
    /// Used in file names (no slashes).
    let fileTag: String
    /// Zero-based device channels; two = a stereo file.
    let channels: [Int]
}

/// Overbridge's Analog Rytm MKII inputs: Main L/R, the eight voice outputs (paired voices share one), external inputs L/R.
let rytmRecorderTracks: [RytmRecorderTrack] = [
    .init(name: "Main", fileTag: "MAIN", channels: [0, 1]),
    .init(name: "BD", fileTag: "BD", channels: [2]),
    .init(name: "SD", fileTag: "SD", channels: [3]),
    .init(name: "RS/CP", fileTag: "RSCP", channels: [4]),
    .init(name: "BT", fileTag: "BT", channels: [5]),
    .init(name: "LT", fileTag: "LT", channels: [6]),
    .init(name: "MT/HT", fileTag: "MTHT", channels: [7]),
    .init(name: "CH/OH", fileTag: "CHOH", channels: [8]),
    .init(name: "CY/CB", fileTag: "CYCB", channels: [9]),
    .init(name: "Input", fileTag: "INPUT", channels: [10, 11]),
]

/// - Parameter number: take number, from 1.
/// - Returns: the take's folder name and file prefix, e.g. `REC_RYTM_03`.
func rytmTakeName(_ number: Int) -> String { String(format: "REC_RYTM_%02d", number) }

/// - Parameter existing: names already in the takes folder.
/// - Returns: one above the highest `REC_RYTM_NN` there, so a take is never overwritten.
func nextRytmTake(existing: [String]) -> Int {
    let used = existing.compactMap { name -> Int? in
        guard name.hasPrefix("REC_RYTM_") else { return nil }
        return Int(name.dropFirst(9).prefix(while: \.isNumber))
    }
    return (used.max() ?? 0) + 1
}

/// - Returns: `<take>_<TAG>.wav`, e.g. `REC_RYTM_03_BD.wav`.
func rytmTrackFileName(take: String, track: RytmRecorderTrack) -> String { "\(take)_\(track.fileTag).wav" }

/// Where takes go: `06 Recordings/RYTM` in the sample library, `~/Music/RYTM` when that library is missing,
/// or the `rytmRecorderRoot` default when set.
func rytmRecordingsRoot() -> URL {
    if let custom = monitorDefaults.string(forKey: "rytmRecorderRoot") { return URL(fileURLWithPath: custom, isDirectory: true) }
    let music = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music", isDirectory: true)
    let recordings = music.appendingPathComponent("Music Production/Samples/User Library/Samples/06 Recordings", isDirectory: true)
    let base = FileManager.default.fileExists(atPath: recordings.path) ? recordings : music
    return base.appendingPathComponent("RYTM", isDirectory: true)
}

/// Meter scale: -60 dBFS … 0 dBFS → 0 … 1.
/// - Parameter amplitude: linear peak.
func rytmMeterPosition(_ amplitude: Float) -> CGFloat {
    guard amplitude > 0.001 else { return 0 }
    return CGFloat(min(1, max(0, (20 * log10(amplitude) + 60) / 60)))
}

/// Writes one take: a 24-bit WAV per armed track, all fed from the same interleaved buffers so they stay sample-aligned.
/// Not thread-safe; use it from one queue.
final class RytmTakeWriter {
    let folder: URL
    private var files: [(track: RytmRecorderTrack, file: AVAudioFile)] = []
    private(set) var frames: AVAudioFramePosition = 0

    /// Creates the take folder and its empty files; nothing is left behind when it throws.
    /// - Parameters:
    ///   - folder: the take folder; must not exist yet.
    ///   - take: file prefix (`REC_RYTM_NN`).
    ///   - tracks: armed tracks.
    ///   - sampleRate: the device rate.
    init(folder: URL, take: String, tracks: [RytmRecorderTrack], sampleRate: Double) throws {
        self.folder = folder
        let manager = FileManager.default
        try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            files = try tracks.map { track in
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: track.channels.count, AVLinearPCMBitDepthKey: 24,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                let url = folder.appendingPathComponent(rytmTrackFileName(take: take, track: track))
                return (track, try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false))
            }
        } catch {
            files.removeAll(); try? manager.removeItem(at: folder); throw error
        }
    }

    /// - Parameters:
    ///   - samples: interleaved float frames from the device.
    ///   - channels: channels per frame in `samples`.
    func write(_ samples: [Float], channels: Int) throws {
        let frameCount = samples.count / channels
        guard frameCount > 0 else { return }
        try samples.withUnsafeBufferPointer { source in
            for (track, file) in files {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frameCount)),
                      let data = buffer.floatChannelData else { continue }
                buffer.frameLength = AVAudioFrameCount(frameCount)
                for (out, channel) in track.channels.enumerated() {
                    let destination = data[out]
                    for frame in 0..<frameCount { destination[frame] = channel < channels ? source[frame * channels + channel] : 0 }
                }
                try file.write(from: buffer)
            }
        }
        frames += AVAudioFramePosition(frameCount)
    }

    /// Fills a capture gap with silence so every stem keeps the take's timeline.
    func writeSilence(frames count: Int, channels: Int) throws { try write([Float](repeating: 0, count: count * channels), channels: channels) }

    /// Closes the files (AVAudioFile finalises the WAV header on release).
    func finish() { files.removeAll() }
}

/// Captures every channel of the Rytm's Overbridge device in one stream, keeps per-channel peaks for the meters and,
/// while recording, hands each buffer to a `RytmTakeWriter`. Independent of the panel's CUE monitoring.
final class RytmRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// Longest capture gap padded with silence; longer gaps are only counted.
    static let maxPaddedGap: Double = 1
    private var session: AVCaptureSession?
    private var output: AVCaptureAudioDataOutput?
    private let queue = DispatchQueue(label: "rytm.recorder.capture", qos: .userInitiated)
    private let lock = NSLock()
    private var peaks: [Float] = []
    private var lastAudio: TimeInterval = 0
    private var recordedFrames: AVAudioFramePosition = 0
    private var dropoutCount = 0
    /// Touched only on `queue`.
    private var writer: RytmTakeWriter?
    private var expectedFrame: Int64?
    private(set) var channelCount = 0
    private(set) var sampleRate: Double = 0
    private(set) var deviceUID: String?
    /// Main thread: a capture or write failure; a running take has already been closed.
    var onError: ((String) -> Void)?
    var isOpen: Bool { session != nil }
    var isRecording: Bool { queue.sync { writer != nil } }

    /// Starts capturing (meters only) from `device`.
    func open(device: AVCaptureDevice) throws {
        close()
        guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(device.activeFormat.formatDescription)?.pointee else {
            throw recorderError("The Rytm has no audio format.")
        }
        let session = AVCaptureSession(), output = AVCaptureAudioDataOutput()
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration(); throw recorderError("Cannot open the Rytm's USB audio.")
        }
        session.addInput(input)
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
                                AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: asbd.mSampleRate]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        session.commitConfiguration()
        NotificationCenter.default.addObserver(self, selector: #selector(runtimeError(_:)), name: .AVCaptureSessionRuntimeError, object: session)
        channelCount = Int(asbd.mChannelsPerFrame); sampleRate = asbd.mSampleRate; deviceUID = device.uniqueID
        self.session = session; self.output = output
        session.startRunning()
    }

    /// Stops capturing; closes a running take first.
    func close() {
        _ = stopRecording()
        guard let session = session else { return }
        NotificationCenter.default.removeObserver(self, name: .AVCaptureSessionRuntimeError, object: session)
        session.stopRunning()
        queue.sync {}
        output?.setSampleBufferDelegate(nil, queue: nil)
        self.session = nil; output = nil; deviceUID = nil
        lock.lock(); peaks = []; lock.unlock()
    }

    /// Opens a take and starts writing from the next buffer.
    /// - Parameters: tracks: armed tracks; folder: new take folder; take: file prefix.
    func startRecording(tracks: [RytmRecorderTrack], folder: URL, take: String) throws {
        guard isOpen, sampleRate > 0 else { throw recorderError("The Rytm's audio is not open.") }
        let writer = try RytmTakeWriter(folder: folder, take: take, tracks: tracks, sampleRate: sampleRate)
        lock.lock(); recordedFrames = 0; dropoutCount = 0; lock.unlock()
        queue.sync { self.expectedFrame = nil; self.writer = writer }
    }

    /// Closes the running take.
    /// - Returns: its folder, length in frames and capture gaps, or nil when nothing was recording.
    func stopRecording() -> (folder: URL, frames: AVAudioFramePosition, dropouts: Int)? {
        let finished: RytmTakeWriter? = queue.sync { let current = writer; writer = nil; current?.finish(); return current }
        guard let take = finished else { return nil }
        return (take.folder, take.frames, dropouts())
    }

    /// - Returns: linear peak per device channel since the last buffer; zeros when audio stopped arriving.
    func meterPeaks() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return Date.timeIntervalSinceReferenceDate - lastAudio < 0.3 ? peaks : peaks.map { _ in 0 }
    }
    func recordedSeconds() -> Double {
        lock.lock(); defer { lock.unlock() }
        return sampleRate > 0 ? Double(recordedFrames) / sampleRate : 0
    }
    func dropouts() -> Int { lock.lock(); defer { lock.unlock() }; return dropoutCount }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mBitsPerChannel == 32,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let channels = Int(asbd.mChannelsPerFrame), bytes = CMBlockBufferGetDataLength(block)
        guard channels > 0, bytes > 0, bytes % (channels * MemoryLayout<Float>.size) == 0 else { return }
        var samples = [Float](repeating: 0, count: bytes / MemoryLayout<Float>.size)
        let copied = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) }
        guard copied == kCMBlockBufferNoErr else { return }
        var bufferPeaks = [Float](repeating: 0, count: channels)
        for (index, value) in samples.enumerated() { bufferPeaks[index % channels] = max(bufferPeaks[index % channels], abs(value)) }
        lock.lock(); peaks = bufferPeaks; lastAudio = Date.timeIntervalSinceReferenceDate; lock.unlock()
        guard let writer = writer else { return }
        let frameCount = samples.count / channels
        let start = Int64((CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds * asbd.mSampleRate).rounded())
        do {
            if let expected = expectedFrame, abs(start - expected) > Int64(frameCount / 2) {
                lock.lock(); dropoutCount += 1; lock.unlock()
                let gap = Int(start - expected)
                if gap > 0, Double(gap) <= Self.maxPaddedGap * asbd.mSampleRate { try writer.writeSilence(frames: gap, channels: channels) }
            }
            expectedFrame = start + Int64(frameCount)
            try writer.write(samples, channels: channels)
            lock.lock(); recordedFrames = writer.frames; lock.unlock()
        } catch {
            writer.finish(); self.writer = nil
            let message = "Recording stopped: \(error.localizedDescription) The take so far is saved."
            DispatchQueue.main.async { self.onError?(message) }
        }
    }

    @objc private func runtimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
        DispatchQueue.main.async { self.onError?("Rytm audio error: \(error?.localizedDescription ?? "unknown"). Recording stopped.") }
    }
    private func recorderError(_ text: String) -> NSError { NSError(domain: "RytmRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
}

/// Recorder checks for `--self-test`: track map, take naming, meter scale, and a real 24-bit take written and read back.
func rytmRecorderSelfTest() {
    precondition(rytmRecorderTracks.count == 10 && rytmRecorderTracks.flatMap(\.channels) == Array(0..<12), "Rytm recorder channel map failed")
    precondition(rytmRecorderTracks.filter { $0.channels.count == 1 }.count == 8, "Rytm recorder needs eight voice tracks")
    precondition(nextRytmTake(existing: []) == 1 && nextRytmTake(existing: ["REC_RYTM_02", "REC_RYTM_10", "REC_BASS_40", ".DS_Store"]) == 11,
                 "Rytm take numbering failed")
    precondition(rytmTrackFileName(take: rytmTakeName(3), track: rytmRecorderTracks[3]) == "REC_RYTM_03_RSCP.wav", "Rytm file naming failed")
    precondition(rytmMeterPosition(0) == 0 && rytmMeterPosition(1) == 1 && abs(rytmMeterPosition(0.031623) - 0.5) < 0.001, "Rytm meter scale failed")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rytm-recorder-test-\(UUID().uuidString)/REC_RYTM_01")
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    do {
        let tracks = [rytmRecorderTracks[0], rytmRecorderTracks[1]]
        let writer = try RytmTakeWriter(folder: folder, take: "REC_RYTM_01", tracks: tracks, sampleRate: 48000)
        // 12 channels, value = channel / 16 + frame / 1024, so each stem's source channel and order are checkable.
        let frames = 64
        let interleaved = (0..<frames * 12).map { Float($0 % 12) / 16 + Float($0 / 12) / 1024 }
        try writer.write(interleaved, channels: 12)
        try writer.writeSilence(frames: 16, channels: 12)
        writer.finish()
        precondition((try? RytmTakeWriter(folder: folder, take: "REC_RYTM_01", tracks: tracks, sampleRate: 48000)) == nil, "Rytm take overwrite not refused")
        let main = try AVAudioFile(forReading: folder.appendingPathComponent("REC_RYTM_01_MAIN.wav"))
        let kick = try AVAudioFile(forReading: folder.appendingPathComponent("REC_RYTM_01_BD.wav"))
        precondition(main.fileFormat.channelCount == 2 && kick.fileFormat.channelCount == 1 && main.length == 80 && kick.length == 80,
                     "Rytm take file layout failed")
        precondition(main.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 24, "Rytm take is not 24-bit")
        let buffer = AVAudioPCMBuffer(pcmFormat: kick.processingFormat, frameCapacity: 80)!
        try kick.read(into: buffer)
        let values = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 80))
        precondition(abs(values[0] - 2.0 / 16) < 1e-5 && abs(values[63] - (2.0 / 16 + 63.0 / 1024)) < 1e-5 && values[64...].allSatisfy { $0 == 0 },
                     "Rytm BD stem content failed")
    } catch {
        preconditionFailure("Rytm take write failed: \(error)")
    }
}
