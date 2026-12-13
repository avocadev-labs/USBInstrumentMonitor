import Cocoa

// Elektron panel look shared by every machine (Octatrack, Analog Rytm, Sidecar, Deluge): the pixel font, panel
// width and margin, the key lights (Octatrack orange, Rytm white, channel-key
// colours) and top-left panel geometry. Machine-specific styles live in their own files.

/// Default key light (HardwareKeyCell) and the Octatrack accent.
let octaOrange = NSColor(srgbRed: 1.0, green: 0.45, blue: 0.08, alpha: 1)
let rytmWhite = NSColor(white: 0.97, alpha: 1)

/// Elektron Pixel Font by savingaurora (CC BY-SA 3.0), shipped in Resources/Fonts with its licence; registered once per process.
private let panelPixelFontName: String? = {
    guard let url = MonitorHost.resourceBundle.url(forResource: "elektron-pixel-font", withExtension: "otf", subdirectory: "Fonts") else { return nil }
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    return "ElektronPixelFont"
}()

/// The Elektron panel font shared by every machine.
/// - Parameter size: wanted point size; snapped to the font's 5 pt pixel steps (minimum 10) so edges stay crisp.
/// - Returns: the Elektron pixel font, or the system font when it is not bundled (the bare self-test binary).
func panelFont(_ size: CGFloat) -> NSFont {
    let snapped = max(10, (size / 5).rounded() * 5)
    return panelPixelFontName.flatMap { NSFont(name: $0, size: snapped) } ?? .systemFont(ofSize: size, weight: .semibold)
}

/// The pixel font has no en dash, middle dot or ellipsis; swaps in glyphs it has rather than a system-font fallback.
func panelPixelText(_ text: String) -> String {
    text.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "·", with: "/").replacingOccurrences(of: "…", with: "...")
}

/// Panel geometry shared by every machine, in points.
enum PanelMetrics {
    static let width: CGFloat = 720
    static let margin: CGFloat = 24
}

/// A rect given from the panel's top-left, converted to AppKit's bottom-left origin.
/// - Parameters: x, top, width, height: position and size measured from the top-left; panelHeight: the panel's full height.
func panelRect(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat, panelHeight: CGFloat) -> NSRect {
    NSRect(x: x, y: panelHeight - top - height, width: width, height: height)
}

/// Dark, slightly grainy panel with hairline dividers between sections.
final class PanelView: NSView {
    var dividers: [NSRect] = [] { didSet { needsDisplay = true } }
    /// Panel colour: near-black for the Octatrack, a touch lighter for the grey Rytm.
    var baseColor = NSColor(srgbRed: 0.105, green: 0.105, blue: 0.11, alpha: 1) { didSet { needsDisplay = true } }
    /// Section dividers; the Rytm finishes set their own.
    var dividerColor = NSColor(white: 1, alpha: 0.08) { didSet { needsDisplay = true } }
    private static let grain: NSColor = {
        let side = 96
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            var generator = SystemRandomNumberGenerator()
            for x in 0..<side { for y in 0..<side {
                NSColor(white: CGFloat.random(in: 0...1, using: &generator), alpha: 0.035).setFill()
                NSRect(x: x, y: y, width: 1, height: 1).fill()
            } }
            return true
        }
        return NSColor(patternImage: image)
    }()
    /// Matte grey aluminium (the grey Rytm): a fine even surface tooth, softly cut dividers and barely shaded edges,
    /// no shine. Off = the plain matte panel.
    var anodized = false { didSet { needsDisplay = true } }
    /// Bead-blasted tooth: tiny light and dark specks with no direction, so the surface reads matte, never brushed.
    private static let tooth: NSColor = {
        let side = 128
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            var generator = SystemRandomNumberGenerator()
            for x in 0..<side { for y in 0..<side {
                let light = Bool.random(using: &generator)
                NSColor(white: light ? 1 : 0, alpha: .random(in: 0...(light ? 0.025 : 0.03), using: &generator)).setFill()
                NSRect(x: x, y: y, width: 1, height: 1).fill()
            } }
            return true
        }
        return NSColor(patternImage: image)
    }()
    override func draw(_ dirtyRect: NSRect) {
        baseColor.setFill(); bounds.fill()
        if anodized { Self.tooth.setFill(); bounds.fill(using: .sourceOver) }
        Self.grain.setFill(); bounds.fill(using: .sourceOver)
        dividerColor.setFill()
        dividers.forEach { $0.fill() }
        guard anodized else { return }
        // Softly cut grooves: a faint lip of light under each dark line.
        NSColor(white: 1, alpha: 0.12).setFill()
        dividers.forEach { NSRect(x: $0.minX, y: $0.minY - 1, width: $0.width, height: 1).fill(using: .sourceOver) }
        // Machined chassis edges: the faintest light along the top, a soft shade along the bottom.
        NSGradient(colorsAndLocations: (NSColor(white: 1, alpha: 0.12), 0), (NSColor(white: 1, alpha: 0), 1))?
            .draw(in: NSRect(x: 0, y: bounds.maxY - 3, width: bounds.width, height: 3), angle: -90)
        NSGradient(colorsAndLocations: (NSColor(white: 0, alpha: 0.12), 0), (NSColor(white: 0, alpha: 0), 1))?
            .draw(in: NSRect(x: 0, y: 0, width: bounds.width, height: 5), angle: 90)
    }
}

/// Converts a point given as fractions of `rect` measured from its top-left into view coordinates.
func fractionPoint(in rect: NSRect, _ fx: CGFloat, _ fy: CGFloat, flipped: Bool) -> NSPoint {
    NSPoint(x: rect.minX + fx * rect.width, y: flipped ? rect.minY + fy * rect.height : rect.maxY - fy * rect.height)
}

/// Square checkbox like the reference design (orange on the Octatrack); the title is drawn to its right.
final class PanelCheckCell: NSButtonCell {
    /// Fill of a ticked box: orange on the Octatrack, white on the Rytm.
    var fillColor = rytmWhite
    /// Title font; nil = the Elektron pixel font.
    var titleFont: NSFont?
    /// Title lettering; the Rytm finishes set their own.
    var titleColor = NSColor(white: 0.86, alpha: 1)
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let flipped = controlView.isFlipped
        let box = NSRect(x: cellFrame.minX + 1, y: cellFrame.midY - 10, width: 20, height: 20)
        let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        if state == .on {
            fillColor.setFill(); path.fill()
            let tick = NSBezierPath()
            tick.move(to: fractionPoint(in: box, 0.24, 0.52, flipped: flipped))
            tick.line(to: fractionPoint(in: box, 0.43, 0.72, flipped: flipped))
            tick.line(to: fractionPoint(in: box, 0.78, 0.3, flipped: flipped))
            tick.lineWidth = 2.4; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            NSColor(white: 0.08, alpha: 1).setStroke(); tick.stroke()
        } else {
            NSColor(white: 0.1, alpha: 1).setFill(); path.fill()
            NSColor(white: 0.38, alpha: 1).setStroke(); path.stroke()
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont ?? panelFont(15), .foregroundColor: titleColor]
        let text = NSAttributedString(string: titleFont == nil ? panelPixelText(title) : title, attributes: attributes)
        text.draw(at: NSPoint(x: box.maxX + 9, y: cellFrame.midY - text.size().height / 2))
    }
}

/// Octatrack key indicator colours: green = ready, red = audio channel selected, yellow = MIDI track selected, grey = unassigned.
let octaReadyGreen = NSColor(srgbRed: 0.24, green: 0.92, blue: 0.36, alpha: 1)
let octaAudioRed = NSColor(srgbRed: 1.0, green: 0.16, blue: 0.12, alpha: 1)
let octaMIDIYellow = NSColor(srgbRed: 1.0, green: 0.84, blue: 0.08, alpha: 1)
let octaUnassignedGray = NSColor(white: 0.5, alpha: 1)

/// What an Octatrack audio-channel key or MIDI-track key shows. The two key sets are separate controls with separate state.
enum OctaChannelLight: Equatable {
    case unassigned, ready, audio, midi

    /// USB audio channel key: red while monitored, otherwise green (in the USB stream) or grey.
    /// - Parameters:
    ///   - selected: the key's channels are being monitored.
    ///   - assigned: the key's channels exist in the connected machine's USB audio stream.
    static func audioKey(selected: Bool, assigned: Bool) -> OctaChannelLight { selected ? .audio : assigned ? .ready : .unassigned }
    /// MIDI track key (M1–M8): yellow while selected, otherwise green (Octatrack MIDI port connected) or grey.
    /// - Parameters:
    ///   - selected: the MIDI track is selected.
    ///   - connected: the Octatrack's MIDI output port is present.
    static func midiKey(selected: Bool, connected: Bool) -> OctaChannelLight { selected ? .midi : connected ? .ready : .unassigned }
    var capColor: NSColor {
        switch self {
        case .unassigned: return octaUnassignedGray
        case .ready: return octaReadyGreen
        case .audio: return octaAudioRed
        case .midi: return octaMIDIYellow
        }
    }
    /// Ready and unassigned keys only tint their rim; selected keys light up fully.
    var isSelected: Bool { self == .audio || self == .midi }
}

extension OctaChannelLight {
    /// Selected keys are fully lit, ready keys only tint their edge, unassigned keys stay dark.
    var ledLevel: LEDLevel { isSelected ? .full : self == .ready ? .edge : .dark }
}

/// Octatrack encoder: black knob with an orange value arc. Drag up/down or scroll to turn; ⌥-click resets to the centre.
final class OctaRemoteKnob: NSView {
    /// nil = the unit never reported this value and the remote never sent it.
    var value: Int? { didSet { needsDisplay = true } }
    var caption = "" { didSet { needsDisplay = true } }
    /// true = the value was sent but the unit has not reported it back: the arc is drawn dashed and dim.
    var pending = false { didSet { if pending != oldValue { needsDisplay = true } } }
    var accent = octaOrange
    /// nil = the Elektron pixel font.
    var captionFont: NSFont?
    /// Called with every new value while turning.
    var onChange: ((Int) -> Void)?
    /// The values the knob turns through; MIDI's 0–127 unless a page edits another scale (a Deluge preset's 0–50).
    var range = 0...127 { didSet { needsDisplay = true } }
    private var centre: Int { (range.lowerBound + range.upperBound + 1) / 2 }
    private var dragStart: (y: CGFloat, value: Int)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func turn(to newValue: Int) {
        let clamped = max(range.lowerBound, min(range.upperBound, newValue))
        guard clamped != value else { return }
        value = clamped; onChange?(clamped)
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) { turn(to: centre); return }
        dragStart = (event.locationInWindow.y, value ?? centre)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        // Shift = fine: one step per 4 points instead of per point.
        let scale: CGFloat = event.modifierFlags.contains(.shift) ? 0.25 : 1
        turn(to: start.value + Int(((event.locationInWindow.y - start.y) * scale).rounded()))
    }
    override func mouseUp(with event: NSEvent) { dragStart = nil }
    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 4 : event.scrollingDeltaY
        guard abs(delta) >= 0.5 else { return }
        turn(to: (value ?? centre) + Int(delta.rounded()))
    }
    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height - 16)
        let dial = NSRect(x: bounds.midX - side / 2, y: 0, width: side, height: side).insetBy(dx: 4, dy: 4)
        let centre = NSPoint(x: dial.midX, y: dial.midY), radius = dial.width / 2
        // Track and value arc run from 7:30 to 4:30 (flipped view: angles grow clockwise on screen).
        let start: CGFloat = 135, sweep: CGFloat = 270
        let track = NSBezierPath(); track.appendArc(withCenter: centre, radius: radius + 2, startAngle: start, endAngle: start + sweep)
        NSColor(white: 1, alpha: 0.12).setStroke(); track.lineWidth = 3; track.stroke()
        let body = NSBezierPath(ovalIn: dial.insetBy(dx: 3, dy: 3))
        NSGraphicsContext.saveGraphicsState()
        let drop = NSShadow(); drop.shadowColor = NSColor(white: 0, alpha: 0.9); drop.shadowBlurRadius = 4; drop.shadowOffset = NSSize(width: 0, height: -2)
        drop.set(); NSColor(white: 0.06, alpha: 1).setFill(); body.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(white: 0.2, alpha: 1), ending: NSColor(white: 0.04, alpha: 1))?.draw(in: body, angle: 90)
        NSColor(white: 1, alpha: 0.15).setStroke(); body.lineWidth = 1; body.stroke()
        if let value {
            let end = start + sweep * CGFloat(value - range.lowerBound) / CGFloat(max(1, range.count - 1))
            let arc = NSBezierPath(); arc.appendArc(withCenter: centre, radius: radius + 2, startAngle: start, endAngle: end)
            if pending { arc.setLineDash([3, 3], count: 2, phase: 0) }
            accent.withAlphaComponent(pending ? 0.55 : 1).setStroke(); arc.lineWidth = 3; arc.lineCapStyle = pending ? .butt : .round; arc.stroke()
            let angle = end * .pi / 180
            let pointer = NSBezierPath()
            pointer.move(to: NSPoint(x: centre.x + cos(angle) * radius * 0.25, y: centre.y + sin(angle) * radius * 0.25))
            pointer.line(to: NSPoint(x: centre.x + cos(angle) * radius * 0.78, y: centre.y + sin(angle) * radius * 0.78))
            NSColor(white: 0.92, alpha: 1).setStroke(); pointer.lineWidth = 2.5; pointer.lineCapStyle = .round; pointer.stroke()
        }
        let text = NSAttributedString(string: captionFont == nil ? panelPixelText(caption) : caption, attributes: [.font: captionFont ?? panelFont(10), .foregroundColor: NSColor(white: 0.82, alpha: 1)])
        text.draw(at: NSPoint(x: bounds.midX - text.size().width / 2, y: dial.maxY + 4))
    }
}

/// A status LED with a label. `color == nil` means the state is unknown: the LED is drawn hollow.
class StatusLamp: NSView {
    var title: String { didSet { needsDisplay = true; setAccessibilityLabel(title) } }
    var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }
    var color: NSColor? { didSet { needsDisplay = true } }
    var titleFont: NSFont
    let textColor: NSColor
    /// - Parameters: `title` the label, `color` the lit LED, `titleFont` and `textColor` the label look.
    init(_ title: String, color: NSColor?, titleFont: NSFont, textColor: NSColor) {
        self.title = title; self.color = color; self.titleFont = titleFont; self.textColor = textColor
        super.init(frame: .zero); setAccessibilityElement(true); setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func draw(_ dirtyRect: NSRect) {
        let dot = NSRect(x: 1, y: bounds.midY - 4, width: 8, height: 8)
        let path = NSBezierPath(ovalIn: dot)
        if let colour = color, lit {
            NSGraphicsContext.saveGraphicsState()
            let bloom = NSShadow(); bloom.shadowColor = colour; bloom.shadowBlurRadius = 5; bloom.set()
            colour.setFill(); path.fill()
            NSGraphicsContext.restoreGraphicsState()
        } else if color != nil {
            NSColor(white: 0.08, alpha: 1).setFill(); path.fill()
            NSColor(white: 1, alpha: 0.18).setStroke(); path.stroke()
        } else {
            NSColor(white: 1, alpha: 0.35).setStroke(); path.lineWidth = 1; path.stroke()
        }
        let text = NSAttributedString(string: title, attributes: [.font: titleFont,
                                                                  .foregroundColor: textColor.withAlphaComponent(lit ? 0.95 : 0.55), .kern: 0.6])
        text.draw(at: NSPoint(x: dot.maxX + 6, y: bounds.midY - text.size().height / 2))
    }
}
