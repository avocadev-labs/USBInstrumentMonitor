import Cocoa

// Elektron hardware look shared by the Octatrack (orange light) and Analog Rytm (white light) panels.

let octaOrange = NSColor(srgbRed: 1.0, green: 0.45, blue: 0.08, alpha: 1)
let rytmWhite = NSColor(white: 0.97, alpha: 1)

/// Elektron Pixel Font by savingaurora (CC BY-SA 3.0), shipped in Resources/Fonts with its licence; registered once per process.
private let octaPixelFontName: String? = {
    guard let url = MonitorHost.resourceBundle.url(forResource: "elektron-pixel-font", withExtension: "otf", subdirectory: "Fonts") else { return nil }
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    return "ElektronPixelFont"
}()

/// The Octatrack panel font.
/// - Parameter size: wanted point size; snapped to the font's 5 pt pixel steps (minimum 10) so edges stay crisp.
/// - Returns: the Elektron pixel font, or the system font when it is not bundled (the bare self-test binary).
func octaFont(_ size: CGFloat) -> NSFont {
    let snapped = max(10, (size / 5).rounded() * 5)
    return octaPixelFontName.flatMap { NSFont(name: $0, size: snapped) } ?? .systemFont(ofSize: size, weight: .semibold)
}

/// The pixel font has no en dash, middle dot or ellipsis; swaps in glyphs it has rather than a system-font fallback.
func octaPixelText(_ text: String) -> String {
    text.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "·", with: "/").replacingOccurrences(of: "…", with: "...")
}

/// Octatrack panel geometry, in points.
enum OctaMetrics {
    static let width: CGFloat = 720
    static let margin: CGFloat = 24
    static let rowPitch: CGFloat = 58
    static let keyHeight: CGFloat = 44
    /// Stereo pair key and mono key widths; the pair key is wider like on the reference panel.
    static let pairKeyWidth: CGFloat = 74
    static let monoKeyWidth: CGFloat = 56
    static let keyGap: CGFloat = 6
    /// Outer column: the T1–T8 track key, or the MAIN / CUE label.
    static let trackColumnWidth: CGFloat = 52
    static let trackColumnGap: CGFloat = 10
    /// Space between the last track row and the MAIN / CUE row (the divider sits in the middle).
    static let sectionGap: CGFloat = 26
    /// MAIN / CUE row: tall enough for the two stacked mode-key columns in the centre.
    static let outputRowHeight: CGFloat = 72
    static let modeKeySize = NSSize(width: 70, height: 28)
    static let modeCaptionHeight: CGFloat = 16
    /// Width of one mirrored half: track column + pair + L + R.
    static var sideWidth: CGFloat { trackColumnWidth + trackColumnGap + pairKeyWidth + 2 * (keyGap + monoKeyWidth) }
}

/// Where the mirrored routing grid puts everything; rects are relative to the grid's bottom-left origin.
struct OctaGridLayout {
    /// One rect per choice (pair × stereo, L, R), in `choices` order.
    var keys: [NSRect] = []
    /// One rect per pair: the square T1–T8 key slot for tracks, the MAIN / CUE label slot for the outputs.
    var labels: [NSRect] = []
    /// Track 8 Normal / Master, Cue Normal / Studio mode keys, centred under the empty middle.
    var modeKeys: [NSRect] = []
    /// Captions over the two mode-key columns.
    var modeCaptions: [NSRect] = []
    /// Horizontal line between the track rows and the MAIN / CUE row.
    var divider: NSRect = .zero
}

/// Mirrored routing grid after the MKII's front panel: T1–T4 on the left as `T | pair | L | R`, T5–T8 on the right as
/// `L | R | pair | T`, then `MAIN | 17–18 | 17 | 18` left and `CUE | 19–20 | 19 | 20` right. Channel numbers never change order.
/// - Parameters:
///   - pairs: number of channel pairs (10 on octabam; extra pairs beyond Cue continue in further output rows).
///   - width: width of the grid view.
///   - height: height of the grid view, from `octaGridHeight`.
/// - Returns: the frames of every key, label slot, mode key and the divider.
func octaGridLayout(pairs: Int, width: CGFloat, height: CGFloat) -> OctaGridLayout {
    let m = OctaMetrics.self
    var layout = OctaGridLayout()
    let trackTop = height, outputTop = height - octaTrackRowsHeight(pairs: pairs) - m.sectionGap
    for pair in 0..<pairs {
        let isTrack = pair < 8
        let right = isTrack ? pair >= 4 : (pair - 8) % 2 == 1
        let row = isTrack ? pair % 4 : (pair - 8) / 2
        let rowHeight = isTrack ? m.rowPitch : m.outputRowHeight
        let y = (isTrack ? trackTop : outputTop) - CGFloat(row) * rowHeight - (rowHeight + m.keyHeight) / 2
        // Outer column, then the three keys in stereo, L, R order measured inwards from that side's outer edge.
        let slot = isTrack ? NSRect(x: 0, y: y - 4, width: m.trackColumnWidth, height: m.keyHeight + 8)
                           : NSRect(x: 0, y: y + 12, width: m.trackColumnWidth + 8, height: 20)
        let pairX = m.trackColumnWidth + m.trackColumnGap
        var xs = [pairX, pairX + m.pairKeyWidth + m.keyGap, pairX + m.pairKeyWidth + 2 * m.keyGap + m.monoKeyWidth]
        let widths = [m.pairKeyWidth, m.monoKeyWidth, m.monoKeyWidth]
        var label = slot
        if right && isTrack {
            // Mirror the column order (L R pair T) but keep each key's width.
            let ordered = [(1, m.monoKeyWidth), (2, m.monoKeyWidth), (0, m.pairKeyWidth)]
            var x = width - m.sideWidth
            for (index, keyWidth) in ordered { xs[index] = x; x += keyWidth + m.keyGap }
            label.origin.x = width - m.trackColumnWidth
        } else if right {
            // CUE keeps the MAIN order (label | pair | L | R) on the right half.
            xs = xs.map { $0 + width - m.sideWidth }
            label.origin.x = width - m.sideWidth
        }
        layout.labels.append(label)
        for key in 0..<3 { layout.keys.append(NSRect(x: xs[key], y: y, width: widths[key], height: m.keyHeight)) }
    }
    let columns = 2, columnGap = (width - 2 * m.sideWidth - CGFloat(columns) * m.modeKeySize.width) / 3
    let modeTop = outputTop - (m.outputRowHeight - m.modeCaptionHeight - 2 * m.modeKeySize.height) / 2
    for column in 0..<columns {
        let x = m.sideWidth + columnGap + CGFloat(column) * (m.modeKeySize.width + columnGap)
        layout.modeCaptions.append(NSRect(x: x - 10, y: modeTop - m.modeCaptionHeight, width: m.modeKeySize.width + 20, height: m.modeCaptionHeight))
        for key in 0..<2 {
            let y = modeTop - m.modeCaptionHeight - CGFloat(key + 1) * m.modeKeySize.height
            layout.modeKeys.append(NSRect(origin: NSPoint(x: x, y: y), size: m.modeKeySize))
        }
    }
    layout.divider = NSRect(x: 0, y: outputTop + m.sectionGap / 2, width: width, height: 1)
    return layout
}

/// Height of the four track rows (fewer when the machine streams fewer pairs).
func octaTrackRowsHeight(pairs: Int) -> CGFloat { CGFloat(min(max(pairs, 1), 4)) * OctaMetrics.rowPitch }

/// Height the mirrored routing grid needs for `pairs` channel pairs: track rows, divider gap, MAIN / CUE rows.
func octaGridHeight(pairs: Int) -> CGFloat {
    let outputRows = CGFloat(max(0, (pairs - 8 + 1) / 2))
    return octaTrackRowsHeight(pairs: pairs) + OctaMetrics.sectionGap + max(1, outputRows) * OctaMetrics.outputRowHeight
}

/// Eight MIDI track keys spread evenly across one row.
/// - Parameter width: width of the row.
/// - Returns: key rects relative to the row's origin.
func octaMIDIKeyFrames(width: CGFloat) -> [NSRect] {
    let gap: CGFloat = 8, keyWidth = (width - gap * 7) / 8
    return (0..<8).map { NSRect(x: CGFloat($0) * (keyWidth + gap), y: 0, width: keyWidth, height: OctaMetrics.keyHeight) }
}

/// A rect given from the panel's top-left, converted to AppKit's bottom-left origin.
/// - Parameters: x, top, width, height: position and size measured from the top-left; panelHeight: the panel's full height.
func panelRect(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat, panelHeight: CGFloat) -> NSRect {
    NSRect(x: x, y: panelHeight - top - height, width: width, height: height)
}

/// Puts `cell` into `button`, keeping its title, target, action and tag.
/// - Parameters:
///   - button: an existing button; configure its type and state after this call.
///   - cell: the Octatrack-style cell to draw it with.
func applyOctaCell(_ button: NSButton, _ cell: NSButtonCell) {
    cell.title = button.title
    cell.target = button.target; cell.action = button.action
    let tag = button.tag
    button.cell = cell
    button.tag = tag
    button.focusRingType = .none
}

/// Converts a point given as fractions of `rect` measured from its top-left into view coordinates.
private func point(in rect: NSRect, _ fx: CGFloat, _ fy: CGFloat, flipped: Bool) -> NSPoint {
    NSPoint(x: rect.minX + fx * rect.width, y: flipped ? rect.minY + fy * rect.height : rect.maxY - fy * rect.height)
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

/// LED colours of the MKII transport keys (user's reference photo): green PLAY triangle, white STOP square, red REC ring.
let ledPlayGreen = NSColor(srgbRed: 0.22, green: 0.95, blue: 0.42, alpha: 1)
let ledStopWhite = NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 1)
let ledRecRed = NSColor(srgbRed: 1.0, green: 0.2, blue: 0.16, alpha: 1)

/// How much of an LED key is lit. Only real state picks a level; nothing animates on its own.
enum LEDLevel {
    /// LED off: printed legend only, no glow.
    case dark
    /// Available but not selected (a ready channel): legend and rim faintly tinted, no bloom.
    case edge
    /// Selected / active: legend glows and light leaks round the cap into the housing.
    case full
}

extension OctaChannelLight {
    /// Selected keys are fully lit, ready keys only tint their edge, unassigned keys stay dark.
    var ledLevel: LEDLevel { isSelected ? .full : self == .ready ? .edge : .dark }
}

/// Fills the ring between `outer` and `inner` with `color`, brighter towards the lower right so the edge light looks uneven
/// like an LED sitting off-centre under the cap.
private func fillUnevenRing(outer: NSBezierPath, inner: NSBezierPath, color: NSColor, strength: CGFloat) {
    let ring = NSBezierPath()
    ring.append(outer); ring.append(inner.reversed); ring.windingRule = .evenOdd
    NSGradient(colorsAndLocations: (color.withAlphaComponent(0.3 * strength), 0), (color.withAlphaComponent(0.85 * strength), 0.4),
               (color.withAlphaComponent(0.5 * strength), 0.7), (color.withAlphaComponent(strength), 1))?.draw(in: ring, angle: -55)
}

/// Shared LED key of the Octatrack and Rytm panels, after the MKII transport keys: a black housing recessed into the panel,
/// a charcoal rubber cap sitting in it, and an LED under the cap whose light leaks round the cap into the housing.
/// Each machine passes its own colours; the body is the same.
/// - Parameters:
///   - rect: the key's outer bounds, housing included.
///   - radius: corner radius of the housing.
///   - color: LED colour.
///   - level: how much of the key is lit.
///   - pressed: the key is held down; the cap sinks into the housing and its shadow shrinks.
///   - flipped: the drawing view is flipped.
/// - Returns: the cap's top face, where the legend goes.
@discardableResult func drawLEDKeyBody(in rect: NSRect, radius: CGFloat, color: NSColor, level: LEDLevel, pressed: Bool, flipped: Bool) -> NSRect {
    let down: CGFloat = flipped ? 1 : -1
    let housingRect = rect.insetBy(dx: 1, dy: 1)
    let housing = NSBezierPath(roundedRect: housingRect, xRadius: radius, yRadius: radius)
    NSColor(white: 0.012, alpha: 1).setFill(); housing.fill()
    NSGraphicsContext.saveGraphicsState()
    housing.addClip()
    // The panel's upper lip shades the top of the recess; the lower lip catches a little room light.
    NSGradient(colorsAndLocations: (NSColor(white: 0, alpha: 0.9), 0), (NSColor(white: 0, alpha: 0), 0.35))?
        .draw(in: housingRect, angle: flipped ? 90 : -90)
    let lowerLip = NSBezierPath(roundedRect: housingRect.insetBy(dx: 0.5, dy: 0.5).offsetBy(dx: 0, dy: -down * 0.6), xRadius: radius, yRadius: radius)
    NSColor(white: 1, alpha: 0.07).setStroke(); lowerLip.lineWidth = 0.8; lowerLip.stroke()

    let inset = min(housingRect.width, housingRect.height) * 0.03 + 2.2
    let face = housingRect.insetBy(dx: inset + (pressed ? 0.4 : 0), dy: inset + (pressed ? 0.4 : 0))
        .offsetBy(dx: 0, dy: pressed ? down * 1.2 : -down * 0.4)
    let capRadius = max(2, radius - inset * 0.6)
    let cap = NSBezierPath(roundedRect: face, xRadius: capRadius, yRadius: capRadius)
    NSGraphicsContext.saveGraphicsState()
    let drop = NSShadow(); drop.shadowColor = NSColor(white: 0, alpha: pressed ? 0.55 : 0.85)
    drop.shadowBlurRadius = pressed ? 1 : 2.5; drop.shadowOffset = NSSize(width: 0, height: pressed ? -0.5 : -1.5)  // shadow offsets ignore flipping
    drop.set(); NSColor(white: 0.04, alpha: 1).setFill(); cap.fill()
    NSGraphicsContext.restoreGraphicsState()
    // LED light in the gap between cap and housing, then its soft spill up the housing walls.
    if level != .dark {
        let lit = level == .full
        fillUnevenRing(outer: NSBezierPath(roundedRect: housingRect.insetBy(dx: 1.2, dy: 1.2), xRadius: radius - 1, yRadius: radius - 1),
                       inner: cap, color: color, strength: lit ? (pressed ? 0.45 : 0.6) : 0.2)
        if lit {
            NSGraphicsContext.saveGraphicsState()
            let spill = NSShadow(); spill.shadowColor = color.withAlphaComponent(0.6); spill.shadowBlurRadius = 4; spill.shadowOffset = .zero; spill.set()
            color.withAlphaComponent(0.3).setStroke(); cap.lineWidth = 1; cap.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    // Rubber cap: lighter where the room light falls on its top edge, almost black at the bottom; a held key sits in shadow.
    NSGradient(colorsAndLocations: (NSColor(white: pressed ? 0.13 : 0.19, alpha: 1), 0), (NSColor(white: pressed ? 0.09 : 0.11, alpha: 1), 0.5),
               (NSColor(white: 0.06, alpha: 1), 1))?.draw(in: cap, angle: flipped ? 90 : -90)
    NSGraphicsContext.saveGraphicsState()
    cap.addClip()
    let sheen = NSRect(x: face.minX, y: flipped ? face.minY : face.midY, width: face.width, height: face.height / 2)
    NSGradient(starting: NSColor(white: 1, alpha: pressed ? 0.02 : 0.05), ending: NSColor(white: 1, alpha: 0))?.draw(in: sheen, angle: flipped ? 90 : -90)
    let topLip = NSBezierPath(roundedRect: face.insetBy(dx: 0.7, dy: 0.7).offsetBy(dx: 0, dy: down * 0.5), xRadius: capRadius, yRadius: capRadius)
    NSColor(white: 1, alpha: pressed ? 0.07 : 0.15).setStroke(); topLip.lineWidth = 0.8; topLip.stroke()
    if level == .full {
        // LED light diffusing through the rubber: a faint wash in the middle and a reflection along the cap's edges.
        NSGradient(starting: color.withAlphaComponent(0.1), ending: color.withAlphaComponent(0))?.draw(in: cap, relativeCenterPosition: .zero)
        let rim = NSBezierPath(roundedRect: face.insetBy(dx: 2.5, dy: 2.5), xRadius: max(1, capRadius - 2), yRadius: max(1, capRadius - 2))
        fillUnevenRing(outer: cap, inner: rim, color: color, strength: 0.2)
    }
    NSGraphicsContext.restoreGraphicsState()
    NSColor(white: 0, alpha: 0.9).setStroke(); cap.lineWidth = 0.8; cap.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return face
}

/// Paints a key legend as LED light, or as the printed grey legend of a dark key.
/// - Parameters:
///   - color: LED colour.
///   - level: `.full` blooms with a white-hot core; `.edge` is a faint tint without bloom; `.dark` is the printed legend.
///   - dim: the key is unavailable (disabled, unassigned); its legend is fainter.
///   - paint: draws the legend (text and/or symbol) in the colour it is given.
func drawLEDLegend(color: NSColor, level: LEDLevel, dim: Bool, _ paint: (NSColor) -> Void) {
    switch level {
    case .dark: paint(NSColor(white: dim ? 0.32 : 0.6, alpha: 1))
    case .edge: paint(color.withAlphaComponent(dim ? 0.35 : 0.6))
    case .full:
        NSGraphicsContext.saveGraphicsState()
        let bloom = NSShadow(); bloom.shadowColor = color.withAlphaComponent(0.9); bloom.shadowBlurRadius = 8; bloom.shadowOffset = .zero; bloom.set()
        paint(color)
        let halo = NSShadow(); halo.shadowColor = color; halo.shadowBlurRadius = 2; halo.shadowOffset = .zero; halo.set()
        paint(color.blended(withFraction: 0.4, of: .white) ?? color)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Draws an SF Symbol tinted in `colour`, centred on `center`.
private func drawTintedSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, colour: NSColor, center: NSPoint) {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) else { return }
    let tinted = NSImage(size: symbol.size, flipped: false) { rect in
        symbol.draw(in: rect); colour.set(); rect.fill(using: .sourceAtop); return true
    }
    let rect = NSRect(x: center.x - tinted.size.width / 2, y: center.y - tinted.size.height / 2, width: tinted.size.width, height: tinted.size.height)
    tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

/// Octatrack Tap Tempo key: unlit black square key with a grey metronome; its caption sits under it on the panel.
final class OctaTapKeyCell: NSButtonCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let flipped = controlView.isFlipped
        let captionHeight: CGFloat = 14
        let side = min(cellFrame.width, cellFrame.height - captionHeight)
        let square = NSRect(x: cellFrame.midX - side / 2, y: flipped ? cellFrame.minY : cellFrame.maxY - side, width: side, height: side)
        let face = drawLEDKeyBody(in: square, radius: side * 0.17, color: .white, level: .dark, pressed: isHighlighted, flipped: flipped)
        drawLEDLegend(color: .white, level: .dark, dim: false) { colour in
            drawTintedSymbol("metronome", pointSize: side * 0.34, weight: .regular, colour: colour, center: NSPoint(x: face.midX, y: face.midY))
        }
        let caption = NSAttributedString(string: octaPixelText(title), attributes: [.font: octaFont(10), .foregroundColor: NSColor(white: 0.82, alpha: 1)])
        let captionY = flipped ? square.maxY + 2 : square.minY - 2 - caption.size().height
        caption.draw(at: NSPoint(x: cellFrame.midX - caption.size().width / 2, y: captionY))
    }
}

/// A physical Elektron key drawn as the shared LED key (`drawLEDKeyBody`): lit keys glow in `lightColor`, dark keys show a grey legend.
final class OctaKeyCell: NSButtonCell {
    /// Lit by the panel's model (routing, mode keys) independently of the button's own state.
    var lit = false
    /// SF Symbol drawn above the title (transport keys).
    var symbolName: String?
    var fontSize: CGFloat = 20
    /// Illumination of a lit key: orange on the Octatrack, white on the Rytm.
    var lightColor = octaOrange
    /// Square track keys (T1–T8) only: square LED key, legend in the `channelLight` colour.
    var isTrackKey = false
    /// Small status LED in the top-right corner (e.g. sampler MON); nil = no LED.
    var ledColor: NSColor?
    /// Rytm transport keys: the MKII sprite family drawn instead of `drawLEDKeyBody`, lit in `lightColor` (RytmButtonArt.swift).
    var art: RytmButtonArt?
    /// Channel and MIDI-track keys only: replaces `lit` / `lightColor` with the ready / audio / MIDI colours; nil = plain key.
    var channelLight: OctaChannelLight? {
        didSet {
            guard let light = channelLight else { return }
            lit = light.isSelected; lightColor = light.capColor
        }
    }

    /// How lit this key is, from the panel's state only: channel keys follow their routing light, other keys `lit` or a latched state.
    var ledLevel: LEDLevel { channelLight?.ledLevel ?? (lit || state == .on ? .full : .dark) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let flipped = controlView.isFlipped
        let level = ledLevel
        let dim = channelLight == .unassigned || !isEnabled
        if let art { return art.drawKey(in: cellFrame, pressed: isHighlighted, color: lightColor, level: level, dim: dim, flipped: flipped) }
        if isTrackKey {
            let side = min(cellFrame.width, cellFrame.height) - 4
            let square = NSRect(x: cellFrame.midX - side / 2, y: cellFrame.midY - side / 2, width: side, height: side)
            let face = drawLEDKeyBody(in: square, radius: side * 0.17, color: lightColor, level: level, pressed: isHighlighted, flipped: flipped)
            return drawLabel(in: face, level: level, dim: dim, font: octaFont(20), flipped: flipped)
        }
        let radius = min(9, cellFrame.height * 0.22)
        let face = drawLEDKeyBody(in: cellFrame.insetBy(dx: 2, dy: 2), radius: radius, color: lightColor, level: level, pressed: isHighlighted, flipped: flipped)
        if let led = ledColor {
            let dot = NSRect(x: face.maxX - 10, y: flipped ? face.minY + 4 : face.maxY - 10, width: 6, height: 6)
            NSGraphicsContext.saveGraphicsState()
            let bloom = NSShadow(); bloom.shadowColor = led; bloom.shadowBlurRadius = 4; bloom.set()
            led.setFill(); NSBezierPath(ovalIn: dot).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        drawLabel(in: face, level: level, dim: dim, font: octaFont(fontSize), flipped: flipped)
    }

    /// The title (and transport symbol above it) as the key's LED legend.
    private func drawLabel(in face: NSRect, level: LEDLevel, dim: Bool, font: NSFont, flipped: Bool) {
        let size = NSAttributedString(string: octaPixelText(title), attributes: [.font: font]).size()
        var textY = face.midY - size.height / 2
        var symbolCenter: NSPoint?
        if symbolName != nil {
            let iconMid = point(in: face, 0.5, 0.34, flipped: flipped)
            symbolCenter = iconMid
            let textTop = point(in: face, 0.5, 0.6, flipped: flipped).y
            textY = flipped ? textTop : textTop - size.height
        }
        drawLEDLegend(color: lightColor, level: level, dim: dim) { colour in
            if let name = symbolName, let center = symbolCenter { drawTintedSymbol(name, pointSize: 15, weight: .bold, colour: colour, center: center) }
            NSAttributedString(string: octaPixelText(title), attributes: [.font: font, .foregroundColor: colour])
                .draw(at: NSPoint(x: face.midX - size.width / 2, y: textY))
        }
    }
}

/// Orange square checkbox like the reference design; the title is drawn to its right.
final class OctaCheckCell: NSButtonCell {
    /// Fill of a ticked box: orange on the Octatrack, white on the Rytm.
    var fillColor = octaOrange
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
            tick.move(to: point(in: box, 0.24, 0.52, flipped: flipped))
            tick.line(to: point(in: box, 0.43, 0.72, flipped: flipped))
            tick.line(to: point(in: box, 0.78, 0.3, flipped: flipped))
            tick.lineWidth = 2.4; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            NSColor(white: 0.08, alpha: 1).setStroke(); tick.stroke()
        } else {
            NSColor(white: 0.1, alpha: 1).setFill(); path.fill()
            NSColor(white: 0.38, alpha: 1).setStroke(); path.stroke()
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont ?? octaFont(15), .foregroundColor: titleColor]
        let text = NSAttributedString(string: titleFont == nil ? octaPixelText(title) : title, attributes: attributes)
        text.draw(at: NSPoint(x: box.maxX + 9, y: cellFrame.midY - text.size().height / 2))
    }
}

/// Dark, slightly grainy panel with hairline dividers between sections.
final class OctaPanelView: NSView {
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
