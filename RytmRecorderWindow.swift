import AVFoundation
import Cocoa

/// Layout of the RECORDER view inside the Rytm panel, measured from the view's top.
enum RecorderMetrics {
    static let width: CGFloat = PanelMetrics.width, margin: CGFloat = PanelMetrics.margin
    static let rowsTop: CGFloat = 44, rowHeight: CGFloat = 28
    static let transportTop = rowsTop + CGFloat(rytmRecorderTracks.count) * rowHeight + 12
    static let height = transportTop + 46 + 28
}

/// Horizontal peak meter, -60 … 0 dBFS: one bar per channel (two for a stereo track), a peak-hold tick and a clip LED
/// that stays lit until clicked.
final class RytmLevelMeter: NSView {
    /// Bar positions 0 … 1 (see `rytmMeterPosition`).
    var levels: [CGFloat] = [] { didSet { if levels != oldValue { needsDisplay = true } } }
    var hold: CGFloat = 0 { didSet { if hold != oldValue { needsDisplay = true } } }
    var clipped = false { didSet { if clipped != oldValue { needsDisplay = true } } }
    /// False while the track is not on the device (2-channel USB mode): drawn dark.
    var available = true { didSet { if available != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        let led = NSRect(x: bounds.maxX - 10, y: bounds.midY - 4, width: 8, height: 8)
        let trough = NSRect(x: 0, y: 0, width: bounds.width - 16, height: bounds.height)
        NSColor(white: 0.05, alpha: 1).setFill(); NSBezierPath(roundedRect: trough, xRadius: 2, yRadius: 2).fill()
        (clipped ? NSColor.systemRed : NSColor(white: 0.22, alpha: 1)).setFill(); NSBezierPath(ovalIn: led).fill()
        guard available, !levels.isEmpty else { return }
        let inner = trough.insetBy(dx: 2, dy: 2)
        let barHeight = (inner.height - CGFloat(levels.count - 1)) / CGFloat(levels.count)
        let gradient = NSGradient(colors: [.systemGreen, .systemGreen, .systemYellow, .systemRed], atLocations: [0, 0.7, 0.88, 1], colorSpace: .sRGB)
        for (index, level) in levels.enumerated() where level > 0 {
            let bar = NSRect(x: inner.minX, y: inner.maxY - CGFloat(index + 1) * barHeight - CGFloat(index), width: inner.width, height: barHeight)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: bar.minX, y: bar.minY, width: bar.width * level, height: bar.height)).addClip()
            gradient?.draw(in: bar, angle: 0)
            NSGraphicsContext.restoreGraphicsState()
        }
        if hold > 0 { rytmWhite.setFill(); NSRect(x: inner.minX + inner.width * hold - 1, y: inner.minY, width: 2, height: inner.height).fill() }
    }
    override func mouseDown(with event: NSEvent) { clipped = false }
}

/// The Rytm panel's RECORDER view: arms and records the Rytm's Overbridge outputs (Main, eight voices, inputs) as aligned
/// 24-bit WAV stems, one folder per take. Hiding the view never stops a take; STOP or quitting the app saves it.
final class RytmRecorderPanel: NSObject {
    private let recorder = RytmRecorder()
    let view = NSView()
    private var panel: NSView { view }
    /// The view is on screen; the capture stays open while hidden only for a running take.
    private var active = false
    /// A take started or ended (the panel lights its RECORDER key while recording).
    var onRecordingChanged: (() -> Void)?
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let takeLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "00:00.0")
    private var armKeys: [NSButton] = [], meters: [RytmLevelMeter] = [], peakLabels: [NSTextField] = []
    private var recordKey: NSButton!, stopKey: NSButton!, allKey: NSButton!
    private var display: [[CGFloat]] = rytmRecorderTracks.map { $0.channels.map { _ in 0 } }
    private var holds: [(value: CGFloat, until: TimeInterval)] = rytmRecorderTracks.map { _ in (0, 0) }
    /// Meter ballistics and the take clock while the view is on screen, paced by the performance mode.
    private var meterTicker: RytmUITicker?
    private var deviceTimer: Timer?
    private var requesting = false
    private var lastTake: URL?
    private var message = ""
    /// Armed tracks by file tag; Main alone by default.
    private var armed = Set(monitorDefaults.stringArray(forKey: "rytmRecorderArmed") ?? ["MAIN"]) {
        didSet { monitorDefaults.set(Array(armed).sorted(), forKey: "rytmRecorderArmed") }
    }

    override init() {
        super.init()
        recorder.onError = { [weak self] text in self?.recordingEnded(note: text) }
        buildViews()
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(appWillTerminate), name: NSApplication.willTerminateNotification, object: nil)
    }
    @objc private func appWillTerminate() { recordingEnded(note: nil) }

    // MARK: Building

    /// A key on the recorder panel: navigation size (RECORD / STOP) or a small function key (ARM, FOLDER).
    private func key(_ title: String, _ action: Selector, tag: Int = 0, light: NSColor = rytmWhite, family: HardwareKeyFamily = .navigation) -> NSButton {
        let button = hardwareKey(title, family: family, light: light, target: self, action: action, tag: tag, type: .momentaryPushIn)
        panel.addSubview(button)
        return button
    }
    private func label(_ text: String, size: CGFloat, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let field = NSTextField(labelWithString: panelPixelText(text))
        field.font = panelFont(size); field.textColor = color
        panel.addSubview(field)
        return field
    }
    private func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        panelRect(x, top, width, height, panelHeight: RecorderMetrics.height)
    }

    private func buildViews() {
        let m = RecorderMetrics.self, right = m.width - m.margin
        panel.frame = NSRect(x: 0, y: 0, width: m.width, height: m.height)
        statusLabel.font = panelFont(10); statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = box(m.margin, 2, right - m.margin, 32); panel.addSubview(statusLabel)
        for (index, track) in rytmRecorderTracks.enumerated() {
            let top = m.rowsTop + CGFloat(index) * m.rowHeight
            let arm = key("ARM", #selector(armClicked(_:)), tag: index, light: .systemRed, family: .function)
            arm.setButtonType(.pushOnPushOff)
            arm.frame = box(m.margin, top, 64, 24); armKeys.append(arm)
            label(track.name, size: 15, color: .labelColor).frame = box(m.margin + 80, top + 3, 90, 20)
            let channels = track.channels.map { String($0 + 1) }.joined(separator: "-")
            label("CH \(channels)", size: 10).frame = box(m.margin + 172, top + 6, 64, 16)
            let meter = RytmLevelMeter()
            meter.frame = box(m.margin + 240, top + 5, right - m.margin - 300, 14)
            meter.toolTip = "Peak level, -60 to 0 dBFS. Click to clear the clip LED."
            panel.addSubview(meter); meters.append(meter)
            let peak = label("", size: 10)
            peak.alignment = .right; peak.frame = box(right - 54, top + 6, 54, 16); peakLabels.append(peak)
        }
        let top = m.transportTop
        recordKey = key("RECORD", #selector(recordClicked), light: .systemRed); recordKey.frame = box(m.margin, top, 130, 46)
        stopKey = key("STOP", #selector(stopClicked)); stopKey.frame = box(m.margin + 140, top, 130, 46)
        allKey = key("ARM ALL", #selector(allClicked), family: .function); allKey.frame = box(m.margin + 290, top, 100, 46)
        key("FOLDER", #selector(folderClicked), family: .function).frame = box(m.margin + 400, top, 100, 46)
        timeLabel.font = panelFont(25); timeLabel.textColor = .labelColor; timeLabel.alignment = .right
        timeLabel.frame = box(right - 170, top + 8, 170, 32); panel.addSubview(timeLabel)
        takeLabel.font = panelFont(10); takeLabel.textColor = .secondaryLabelColor
        takeLabel.frame = box(m.margin, top + 54, right - m.margin, 18); panel.addSubview(takeLabel)
    }
    /// Section rules between status, track rows and transport, in this view's coordinates (drawn by the Rytm panel background).
    var dividers: [NSRect] {
        let m = RecorderMetrics.self, right = m.width - m.margin
        return [box(m.margin, m.rowsTop - 6, right - m.margin, 1), box(m.margin, m.transportTop - 6, right - m.margin, 1)]
    }

    // MARK: Device

    /// The Rytm input with the most channels (Overbridge's 12-channel device beats the 2-channel class-compliant one).
    private func rytmDevice() -> AVCaptureDevice? {
        AVCaptureDevice.devices(for: .audio)
            .filter { $0.localizedName.lowercased().contains("rytm") }
            .max { channelCount(of: $0) < channelCount(of: $1) }
    }
    private func channelCount(of device: AVCaptureDevice) -> Int {
        Int(CMAudioFormatDescriptionGetStreamBasicDescription(device.activeFormat.formatDescription)?.pointee.mChannelsPerFrame ?? 0)
    }
    /// Opens the capture when the Rytm appears, closes (saving a take) when it goes.
    private func followDevice() {
        let device = rytmDevice()
        if let device = device, recorder.deviceUID == device.uniqueID, recorder.channelCount == channelCount(of: device) { return refresh() }
        if recorder.isOpen {
            let saved = recorder.isRecording
            recorder.close()
            if saved { recordingEnded(note: "The Rytm's audio went away. The take so far is saved.") }
        }
        guard let device = device, !requesting else { return refresh() }
        requesting = true
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.requesting = false
                guard self.active || self.recorder.isRecording else { return }
                guard allowed else { self.message = "Allow microphone access in System Settings > Privacy & Security > Microphone."; return self.refresh() }
                do { try self.recorder.open(device: device); self.message = "" } catch { self.message = error.localizedDescription }
                self.refresh()
            }
        }
    }
    private func available(_ track: RytmRecorderTrack) -> Bool { recorder.isOpen && track.channels.allSatisfy { $0 < recorder.channelCount } }

    // MARK: Actions

    @objc private func armClicked(_ sender: NSButton) {
        let tag = rytmRecorderTracks[sender.tag].fileTag
        if armed.contains(tag) { armed.remove(tag) } else { armed.insert(tag) }
        refresh()
    }
    @objc private func allClicked() {
        let tags = Set(rytmRecorderTracks.filter(available).map(\.fileTag))
        armed = armed.isSuperset(of: tags) && !tags.isEmpty ? [] : tags
        refresh()
    }
    @objc private func recordClicked() {
        guard !recorder.isRecording else { return }
        let tracks = rytmRecorderTracks.filter { armed.contains($0.fileTag) && available($0) }
        guard !tracks.isEmpty else { message = recorder.isOpen ? "Arm at least one track." : "The Rytm's USB audio is not connected."; return refresh() }
        let root = rytmRecordingsRoot()
        let take = rytmTakeName(nextRytmTake(existing: (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []))
        let folder = root.appendingPathComponent(take, isDirectory: true)
        do {
            try recorder.startRecording(tracks: tracks, folder: folder, take: take)
            lastTake = folder; message = ""; onRecordingChanged?()
            holds = holds.map { _ in (0, 0) }; meters.forEach { $0.clipped = false }
        } catch { message = "Cannot start: \(error.localizedDescription)" }
        refresh()
    }
    @objc private func stopClicked() { recordingEnded(note: nil) }
    @objc private func folderClicked() {
        if let take = lastTake, FileManager.default.fileExists(atPath: take.path) { return NSWorkspace.shared.activateFileViewerSelecting([take]) }
        let root = rytmRecordingsRoot()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }
    /// Closes a running take and reports it.
    /// - Parameter note: why it ended, when not by STOP.
    private func recordingEnded(note: String?) {
        if let take = recorder.stopRecording() {
            let seconds = recorder.sampleRate > 0 ? Double(take.frames) / recorder.sampleRate : 0
            let gaps = take.dropouts == 0 ? "" : " / \(take.dropouts) capture gap\(take.dropouts == 1 ? "" : "s") padded with silence"
            message = "Saved \(take.folder.lastPathComponent) (\(formatTime(seconds)))\(gaps)."
        }
        if let note = note { message = note + (message.isEmpty ? "" : " " + message) }
        if !active { closeCapture() }
        refresh()
        onRecordingChanged?()
    }

    // MARK: Display

    private func formatTime(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded(.down))
        return String(format: "%02d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
    private func refresh() {
        let recording = recorder.isRecording
        for (index, track) in rytmRecorderTracks.enumerated() {
            let key = armKeys[index]
            key.state = armed.contains(track.fileTag) ? .on : .off
            key.isEnabled = !recording
            meters[index].available = available(track)
        }
        (recordKey.cell as? HardwareKeyCell)?.lit = recording; recordKey.needsDisplay = true
        allKey.isEnabled = !recording
        let device: String
        if !recorder.isOpen { device = "Rytm audio not connected. Set USB CONFIG to OVERBRIDGE with Overbridge installed for the voice outputs." }
        else if recorder.channelCount < 10 { device = "\(recorder.channelCount)-channel USB audio: only Main can record. Set USB CONFIG to OVERBRIDGE for the voices." }
        else { device = "Overbridge / \(recorder.channelCount) channels / \(Int(recorder.sampleRate)) Hz / 24-bit WAV" }
        statusLabel.stringValue = panelPixelText(message.isEmpty ? device : message + "\n" + device)
        let root = rytmRecordingsRoot()
        let place = (root.path as NSString).abbreviatingWithTildeInPath
        if recording, let take = lastTake { takeLabel.stringValue = panelPixelText("Recording \(take.lastPathComponent) into \(place)") }
        else {
            let next = rytmTakeName(nextRytmTake(existing: (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []))
            takeLabel.stringValue = panelPixelText("Next take \(next) in \(place)")
        }
        if !recording { timeLabel.stringValue = formatTime(0) }
    }
    /// 30 Hz: meter ballistics (instant attack, ~50 dB/s fall, 1.5 s peak hold) and the take clock.
    private func tick() {
        let peaks = recorder.meterPeaks(), now = Date.timeIntervalSinceReferenceDate
        for (index, track) in rytmRecorderTracks.enumerated() {
            let values = track.channels.map { $0 < peaks.count ? peaks[$0] : 0 }
            display[index] = zip(display[index], values).map { old, value in max(rytmMeterPosition(value), old - 0.028) }
            let top = display[index].max() ?? 0
            if top >= holds[index].value || now > holds[index].until { holds[index] = (top, now + 1.5) }
            if values.contains(where: { $0 >= 0.999 }) { meters[index].clipped = true }
            meters[index].levels = display[index]; meters[index].hold = holds[index].value
            let hold = holds[index].value
            peakLabels[index].stringValue = hold > 0 ? String(format: "%.1f", Double(hold) * 60 - 60) : ""
        }
        if recorder.isRecording { timeLabel.stringValue = formatTime(recorder.recordedSeconds()) }
    }

    // MARK: Showing

    /// The view became visible: follow the Rytm's audio and run the meters.
    func activate() {
        active = true
        guard meterTicker == nil else { return refresh() }
        followDevice()
        meterTicker = RytmUIClock.shared.add(.meter, view: view, polls: true) { [weak self] in self?.tick() }
        let device = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.followDevice() }
        RunLoop.main.add(device, forMode: .common); deviceTimer = device
    }
    /// The view was hidden: a running take keeps recording; otherwise the capture closes until the view is shown again.
    func deactivate() {
        active = false
        if !recorder.isRecording { closeCapture() }
    }
    private func closeCapture() {
        meterTicker = nil; deviceTimer?.invalidate(); deviceTimer = nil
        recorder.close()
    }
    /// True while a take is being written, for the RECORDER key's light.
    var isRecording: Bool { recorder.isRecording }
}
