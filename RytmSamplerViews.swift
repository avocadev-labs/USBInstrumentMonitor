import Cocoa
import AVFoundation

/// Rytm data-entry knob: black dial, white value arc (from the centre for bipolar values), the value as the machine shows it,
/// and a dot for where the value comes from (white = read from the Rytm, amber = sent, red = the Rytm kept another value).
/// Drag up/down or scroll to turn, Shift = fine, ⌥-click = reset. Disabled knobs show why in their tooltip.
final class RytmKnob: NSView {
    /// The MKII encoder sprite (Buttons/encoder_idle.png), turned to the value; nil = drawn cap and pointer.
    private static let encoderArt = RytmButtonArt.named("encoder")
    var param: RytmParam? { didSet { needsDisplay = true } }
    var value: Int? { didSet { needsDisplay = true } }
    var source = RytmValueSource.unknown { didSet { needsDisplay = true } }
    var enabled = true { didSet { needsDisplay = true } }
    var onChange: ((Int) -> Void)?
    private var dragStart: (y: CGFloat, value: Int)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Steps per point of drag: the whole range in about 160 points, so STA / END (15 360 steps) stay usable.
    private var stepsPerPoint: CGFloat { CGFloat(max(1, (param?.range.count ?? 128))) / 160 }
    /// One keyboard step (RytmKeyboardHost.swift): like a scroll tick, 32 raw steps on two-byte parameters; coarse = 8 ticks.
    func nudge(steps: Int, coarse: Bool) {
        guard let param else { return }
        turn(to: (value ?? param.resetValue) + steps * (param.fine ? 32 : 1) * (coarse ? 8 : 1))
    }
    /// The parameter's reset value, as ⌥-click.
    func reset() { if let param { turn(to: param.resetValue) } }
    private func turn(to newValue: Int) {
        guard enabled, let param else { return }
        let clamped = min(max(newValue, param.range.lowerBound), param.range.upperBound)
        guard clamped != value else { return }
        value = clamped; source = .sent; onChange?(clamped)
    }
    override func mouseDown(with event: NSEvent) {
        guard enabled, let param else { return }
        if event.modifierFlags.contains(.option) { turn(to: param.resetValue); return }
        dragStart = (event.locationInWindow.y, value ?? param.resetValue)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let scale = stepsPerPoint * (event.modifierFlags.contains(.shift) ? 0.1 : 1)
        turn(to: start.value + Int(((event.locationInWindow.y - start.y) * max(scale, 0.25)).rounded()))
    }
    override func mouseUp(with event: NSEvent) { dragStart = nil }
    override func scrollWheel(with event: NSEvent) {
        guard let param else { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 4 : event.scrollingDeltaY
        guard abs(delta) >= 0.5 else { return }
        let step = param.fine ? (event.modifierFlags.contains(.shift) ? 1 : 32) : 1
        turn(to: (value ?? param.resetValue) + Int(delta.rounded()) * step)
    }
    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = enabled && param != nil ? 1 : 0.35
        let side = min(bounds.width, bounds.height - 30)
        let dial = NSRect(x: bounds.midX - side / 2, y: 14, width: side, height: side).insetBy(dx: 5, dy: 5)
        let centre = NSPoint(x: dial.midX, y: dial.midY), radius = dial.width / 2
        let start: CGFloat = 135, sweep: CGFloat = 270
        let track = NSBezierPath(); track.appendArc(withCenter: centre, radius: radius + 2, startAngle: start, endAngle: start + sweep)
        NSColor(white: 1, alpha: 0.12 * alpha).setStroke(); track.lineWidth = 3; track.stroke()
        var pointerAngle: CGFloat?
        if let param, let value {
            let span = CGFloat(max(1, param.range.upperBound - param.range.lowerBound))
            let fraction = CGFloat(value - param.range.lowerBound) / span
            let bipolar = param.resetValue > param.range.lowerBound // centred controls draw from the middle
            let from = bipolar ? start + sweep / 2 : start, to = start + sweep * fraction
            let arc = NSBezierPath(); arc.appendArc(withCenter: centre, radius: radius + 2, startAngle: min(from, to), endAngle: max(from, to))
            rytmWhite.withAlphaComponent(alpha).setStroke(); arc.lineWidth = 3; arc.lineCapStyle = .round; arc.stroke()
            pointerAngle = to
        }
        if let art = Self.encoderArt {
            // The sprite's position dot is the pointer; unread parameters show the cap at rest.
            art.drawEncoder(centre: centre, radius: radius - 3, angle: pointerAngle, fraction: alpha)
        } else {
            let body = NSBezierPath(ovalIn: dial.insetBy(dx: 3, dy: 3))
            NSGraphicsContext.saveGraphicsState()
            let drop = NSShadow(); drop.shadowColor = NSColor(white: 0, alpha: 0.9); drop.shadowBlurRadius = 4; drop.shadowOffset = NSSize(width: 0, height: -2)
            drop.set(); NSColor(white: 0.06, alpha: 1).setFill(); body.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: NSColor(white: 0.24, alpha: alpha), ending: NSColor(white: 0.05, alpha: alpha))?.draw(in: body, angle: 90)
            NSColor(white: 1, alpha: 0.15).setStroke(); body.lineWidth = 1; body.stroke()
            if let to = pointerAngle {
                let angle = to * .pi / 180
                let pointer = NSBezierPath()
                pointer.move(to: NSPoint(x: centre.x + cos(angle) * radius * 0.25, y: centre.y + sin(angle) * radius * 0.25))
                pointer.line(to: NSPoint(x: centre.x + cos(angle) * radius * 0.78, y: centre.y + sin(angle) * radius * 0.78))
                NSColor(white: 0.95, alpha: alpha).setStroke(); pointer.lineWidth = 2.5; pointer.lineCapStyle = .round; pointer.stroke()
            }
        }
        let dotColour: NSColor? = switch source {
        case .confirmed: rytmWhite
        case .sent: .systemOrange
        case .rejected: .systemRed
        case .unknown: nil
        }
        if let dotColour, param != nil {
            dotColour.setFill(); NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 9, y: 2, width: 6, height: 6)).fill()
        }
        // Caption and value are printed on the panel, so they take the finish's lettering.
        let ink = RytmFinish.current.ink
        func text(_ string: String, y: CGFloat, size: CGFloat, emphasis: CGFloat) {
            let attributed = NSAttributedString(string: panelPixelText(string), attributes: [.font: panelFont(size), .foregroundColor: ink.withAlphaComponent(emphasis * alpha)])
            attributed.draw(at: NSPoint(x: bounds.midX - attributed.size().width / 2, y: y))
        }
        text(param?.label ?? "", y: 0, size: 10, emphasis: 0.85)
        text(param?.display(value) ?? "", y: bounds.height - 14, size: 10, emphasis: 1)
    }
}

/// A local audio file shown as the selected track's sample: mono peaks for drawing, Mac-side preview.
/// It is only a picture of the file the user picked; the Rytm's own sample audio is not readable over MIDI.
struct RytmLocalSample {
    let url: URL
    /// Length converted to the Rytm's 48 kHz, for comparing with the slot's size.
    let frames48k: Int
    /// Peak magnitude per bucket over the whole file (4096 buckets).
    let peaks: [Float]

    /// Reads and mixes the file to mono peaks.
    /// - Throws: when AVFoundation cannot open or read it.
    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw CocoaError(.fileReadCorruptFile) }
        try file.read(into: buffer)
        let count = Int(buffer.frameLength), channels = Int(format.channelCount), buckets = 4096
        var peaks = [Float](repeating: 0, count: buckets)
        if let data = buffer.floatChannelData {
            for frame in 0..<count {
                var sample: Float = 0
                for channel in 0..<channels { sample += data[channel][frame] }
                let bucket = frame * buckets / count
                peaks[bucket] = max(peaks[bucket], abs(sample / Float(channels)))
            }
        }
        self.url = url; self.peaks = peaks
        frames48k = Int((Double(count) * 48_000 / format.sampleRate).rounded())
    }
}

/// Writes `source` as a 16-bit, 48 kHz, mono WAV (the Rytm's native format) into `folder`, never over an existing file.
/// - Returns: the new file.
/// - Throws: on read, convert or write failure.
func rytmPrepareForTransfer(_ source: URL, into folder: URL) throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let input = try AVAudioFile(forReading: source)
    guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: input.processingFormat, to: mono),
          let sourceBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length)) else { throw CocoaError(.fileReadUnsupportedScheme) }
    try input.read(into: sourceBuffer)
    // Mono = the average of every channel, written into channel 0, which the converter then takes alone.
    if input.processingFormat.channelCount > 1 { converter.channelMap = [0] }
    let capacity = AVAudioFrameCount(Double(sourceBuffer.frameLength) * 48_000 / input.processingFormat.sampleRate) + 1024
    guard let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: capacity) else { throw CocoaError(.fileWriteUnknown) }
    if input.processingFormat.channelCount > 1, let data = sourceBuffer.floatChannelData {
        let channels = Int(input.processingFormat.channelCount)
        for frame in 0..<Int(sourceBuffer.frameLength) {
            var sum: Float = 0
            for channel in 0..<channels { sum += data[channel][frame] }
            data[0][frame] = sum / Float(channels)
        }
    }
    var fed = false, failure: NSError?
    converter.convert(to: output, error: &failure) { _, status in
        if fed { status.pointee = .endOfStream; return nil }
        fed = true; status.pointee = .haveData; return sourceBuffer
    }
    if let failure { throw failure }
    var name = source.deletingPathExtension().lastPathComponent, target = folder.appendingPathComponent(name + ".wav"), copy = 2
    while FileManager.default.fileExists(atPath: target.path) { target = folder.appendingPathComponent("\(name) \(copy).wav"); copy += 1 }
    name = target.lastPathComponent
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    let file = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: output)
    return target
}

/// SMPL page 2: the waveform of the linked local file with the Rytm's STA / END (0–120, 1/128 steps) as draggable markers.
/// END below STA = reverse playback (arrow points left), LOP ON = loop mark. Scroll to move, ⌘-scroll / pinch / ± to zoom.
final class RytmWaveformView: NSView {
    var sample: RytmLocalSample? { didSet { needsDisplay = true } }
    /// STA / END in 1/128 steps (0…15 360); nil = not read from the Rytm yet.
    var start: Int?, end: Int?
    var loop = false
    var editable = true
    /// Called with the marker (true = START) and its new value while dragging.
    var onMarker: ((_ isStart: Bool, _ value: Int) -> Void)?
    /// A file was dropped from Finder.
    var onDrop: ((URL) -> Void)?
    var emptyText = "No local file linked. Drop the matching WAV / AIFF here or use LOAD FILE."
    private(set) var zoom: CGFloat = 1
    private var offset: CGFloat = 0
    private var dragging: Bool?
    static let fullScale = 120 * 128
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }

    func setZoom(_ next: CGFloat, around fraction: CGFloat? = nil) {
        let anchor = fraction ?? (offset + 0.5 / zoom)
        zoom = min(max(next, 1), 64)
        offset = min(max(anchor - 0.5 / zoom, 0), 1 - 1 / zoom)
        needsDisplay = true
    }
    private func x(_ fraction: CGFloat) -> CGFloat { (fraction - offset) * zoom * bounds.width }
    private func fraction(atX x: CGFloat) -> CGFloat { min(max(offset + x / bounds.width / zoom, 0), 1) }
    private func fraction(_ value: Int?) -> CGFloat? { value.map { CGFloat($0) / CGFloat(Self.fullScale) } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.04, alpha: 1).setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        NSColor(white: 1, alpha: 0.1).setStroke(); NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
        let midY = bounds.midY, half = bounds.height / 2 - 14
        let lo = fraction(start), hi = fraction(end)
        if let lo, let hi {
            let region = NSRect(x: x(min(lo, hi)), y: 4, width: max(1, x(max(lo, hi)) - x(min(lo, hi))), height: bounds.height - 8)
            NSColor(white: 1, alpha: 0.07).setFill(); region.fill()
        }
        if let sample {
            let path = NSBezierPath(), count = sample.peaks.count
            let columns = Int(bounds.width)
            for column in 0..<columns {
                let from = fraction(atX: CGFloat(column)), to = fraction(atX: CGFloat(column + 1))
                let a = Int(from * CGFloat(count)), b = max(a + 1, Int(to * CGFloat(count)))
                let peak = CGFloat(sample.peaks[min(a, count - 1)..<min(b, count)].max() ?? 0)
                path.move(to: NSPoint(x: CGFloat(column) + 0.5, y: midY - peak * half))
                path.line(to: NSPoint(x: CGFloat(column) + 0.5, y: midY + peak * half + 0.5))
            }
            NSColor(white: 0.85, alpha: 1).setStroke(); path.lineWidth = 1; path.stroke()
        } else {
            let text = NSAttributedString(string: panelPixelText(emptyText), attributes: [.font: panelFont(10), .foregroundColor: NSColor.secondaryLabelColor])
            text.draw(at: NSPoint(x: bounds.midX - text.size().width / 2, y: midY - 6))
        }
        for (isStart, value) in [(true, lo), (false, hi)] {
            guard let value else { continue }
            let px = x(value)
            guard px >= -1, px <= bounds.width + 1 else { continue }
            (isStart ? rytmWhite : NSColor.systemOrange).setFill()
            NSRect(x: px - 1, y: 0, width: 2, height: bounds.height).fill()
            let flag = NSAttributedString(string: isStart ? "STA" : "END", attributes: [.font: panelFont(10), .foregroundColor: NSColor.black])
            let box = NSRect(x: isStart ? px : px - flag.size().width - 6, y: isStart ? 2 : bounds.height - 15, width: flag.size().width + 6, height: 13)
            NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill(); flag.draw(at: NSPoint(x: box.minX + 3, y: box.minY))
        }
        if let lo, let hi {
            let reverse = hi < lo
            let label = (reverse ? "◀ REVERSE" : "FORWARD ▶") + (loop ? "  ⟲ LOOP" : "")
            let text = NSAttributedString(string: label, attributes: [.font: panelFont(10), .foregroundColor: reverse ? NSColor.systemOrange : NSColor(white: 0.8, alpha: 1)])
            text.draw(at: NSPoint(x: bounds.width - text.size().width - 8, y: 3))
        }
        if zoom > 1 {
            let bar = NSRect(x: offset * bounds.width, y: bounds.height - 3, width: bounds.width / zoom, height: 2)
            NSColor(white: 1, alpha: 0.35).setFill(); bar.fill()
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard editable, let lo = fraction(start), let hi = fraction(end) else { return }
        let point = convert(event.locationInWindow, from: nil)
        dragging = abs(point.x - x(lo)) <= abs(point.x - x(hi))
        mouseDragged(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let isStart = dragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        var value = Int((fraction(atX: point.x) * CGFloat(Self.fullScale)).rounded())
        // Like [FUNC] on the machine: Shift snaps to whole values.
        if event.modifierFlags.contains(.shift) { value = (value + 64) / 128 * 128 }
        if isStart { start = value } else { end = value }
        needsDisplay = true
        onMarker?(isStart, value)
    }
    override func mouseUp(with event: NSEvent) { dragging = nil }
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let anchor = fraction(atX: convert(event.locationInWindow, from: nil).x)
            setZoom(zoom * (1 + event.scrollingDeltaY / 50), around: anchor); return
        }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        offset = min(max(offset - delta / bounds.width / zoom, 0), 1 - 1 / zoom)
        needsDisplay = true
    }
    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), around: fraction(atX: convert(event.locationInWindow, from: nil).x))
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { droppedURL(sender) == nil ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = droppedURL(sender) else { return false }
        onDrop?(url); return true
    }
    private func droppedURL(_ sender: NSDraggingInfo) -> URL? {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }
}
