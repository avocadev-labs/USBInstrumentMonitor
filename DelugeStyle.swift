import Cocoa

// Synthstrom Deluge hardware look: charcoal panel, cream rubber pads that light up, small LEDs.

let delugeCharcoal = NSColor(srgbRed: 0x2E / 255.0, green: 0x2B / 255.0, blue: 0x2C / 255.0, alpha: 1)
let delugeCream = NSColor(srgbRed: 0.953, green: 0.922, blue: 0.867, alpha: 1)
/// Selected / routed pads: the Deluge's cool pad light, distinct from the Octatrack orange and the Rytm white.
let delugeLED = NSColor(srgbRed: 0.36, green: 0.90, blue: 0.80, alpha: 1)
/// Signal-present LEDs.
let delugeSignal = NSColor(srgbRed: 0.45, green: 1.0, blue: 0.35, alpha: 1)
/// Something needs attention (silenced route, nothing arriving).
let delugeAmber = NSColor(srgbRed: 1.0, green: 0.72, blue: 0.25, alpha: 1)

/// Lights a hardware key cell (Octatrack, Rytm or Deluge style); `setOctaLit` works through this.
protocol HardwareLitCell: AnyObject { var lit: Bool { get set } }
extension OctaKeyCell: HardwareLitCell {}

/// The pixel mark as a view; the square size is whole points, so it stays sharp at any backing scale.
final class DelugeLogoView: NSView {
    var cell: CGFloat = 3 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var color = delugeCream { didSet { needsDisplay = true } }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(DelugeLogo.columns) * cell, height: CGFloat(DelugeLogo.rows.count) * cell) }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        let size = intrinsicContentSize
        DelugeLogo.fill(at: backingAlignedRect(NSRect(x: 0, y: bounds.midY - size.height / 2, width: size.width, height: size.height), options: .alignAllEdgesNearest).origin, cell: cell)
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "Synthstrom Deluge logo" }
}

/// The mark as a template image for the menu bar.
/// - Parameter cell: square size in points (1.5 = 3 Retina pixels).
func delugeLogoImage(cell: CGFloat = 1.5) -> NSImage {
    let size = NSSize(width: CGFloat(DelugeLogo.columns) * cell + 4, height: 18)
    let image = NSImage(size: size, flipped: false) { _ in
        NSColor.labelColor.setFill()
        DelugeLogo.fill(at: NSPoint(x: 2, y: ((18 - CGFloat(DelugeLogo.rows.count) * cell) / 2).rounded()), cell: cell)
        return true
    }
    image.isTemplate = true
    return image
}

/// Label fonts: SF Rounded, close to the Deluge's own lettering.
func delugeFont(_ size: CGFloat, weight: NSFont.Weight = .medium) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
}

/// A cream rubber pad. Lit pads glow in `lightColor`; an optional corner LED shows signal level.
final class DelugePadCell: NSButtonCell, HardwareLitCell {
    var lit = false
    var lightColor = delugeLED
    var fontSize: CGFloat = 12
    /// SF Symbol drawn above the title (transport pads).
    var symbolName: String?
    /// Corner signal LED: nil = no LED, 0 = dark, up to 1 = full brightness.
    var signal: Float?
    /// Charcoal face with a cream label (black piano keys).
    var dark = false

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let on = lit || state == .on
        let down: CGFloat = controlView.isFlipped ? 1 : -1
        let body = cellFrame.insetBy(dx: 2, dy: 3).offsetBy(dx: 0, dy: -down)
        let face = isHighlighted ? body.offsetBy(dx: 0, dy: down * 1.5) : body
        let radius: CGFloat = 4
        let shadow = NSBezierPath(roundedRect: body.offsetBy(dx: 0, dy: down * 2.5), xRadius: radius, yRadius: radius)
        NSColor(white: 0, alpha: 0.55).setFill(); shadow.fill()
        let cap = NSBezierPath(roundedRect: face, xRadius: radius, yRadius: radius)
        let alpha: CGFloat = isEnabled ? 1 : 0.45
        if on {
            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow(); glow.shadowColor = lightColor.withAlphaComponent(0.7 * alpha); glow.shadowBlurRadius = 8; glow.set()
            lightColor.withAlphaComponent(alpha).setFill(); cap.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: NSColor(white: 1, alpha: 0.45 * alpha), ending: lightColor.withAlphaComponent(0))?.draw(in: cap, relativeCenterPosition: .zero)
        } else if dark {
            NSGradient(starting: NSColor(white: isHighlighted ? 0.1 : 0.24, alpha: alpha), ending: NSColor(white: 0.1, alpha: alpha))?
                .draw(in: cap, angle: controlView.isFlipped ? 90 : -90)
        } else {
            let top = NSColor(srgbRed: 0.95, green: 0.92, blue: 0.85, alpha: alpha)
            let bottom = NSColor(srgbRed: 0.84, green: 0.80, blue: 0.72, alpha: alpha)
            NSGradient(starting: isHighlighted ? bottom : top, ending: bottom)?.draw(in: cap, angle: controlView.isFlipped ? 90 : -90)
        }
        NSColor(white: 0, alpha: 0.35).setStroke(); cap.lineWidth = 1; cap.stroke()
        if let level = signal { drawSignal(level, in: face, flipped: controlView.isFlipped) }
        drawLabel(in: face, flipped: controlView.isFlipped, alpha: alpha)
    }

    private func drawSignal(_ level: Float, in face: NSRect, flipped: Bool) {
        let dot = NSRect(x: face.maxX - 9, y: flipped ? face.minY + 4 : face.maxY - 9, width: 5, height: 5)
        let colour = level > 0 ? delugeSignal.withAlphaComponent(0.35 + 0.65 * CGFloat(min(level, 1))) : NSColor(white: 0, alpha: 0.25)
        NSGraphicsContext.saveGraphicsState()
        if level > 0 { let bloom = NSShadow(); bloom.shadowColor = delugeSignal; bloom.shadowBlurRadius = 3; bloom.set() }
        colour.setFill(); NSBezierPath(ovalIn: dot).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawLabel(in face: NSRect, flipped: Bool, alpha: CGFloat) {
        let colour = (dark ? delugeCream : delugeCharcoal).withAlphaComponent(alpha)
        let text = NSAttributedString(string: title, attributes: [.font: delugeFont(fontSize, weight: .semibold), .foregroundColor: colour])
        let size = text.size()
        guard let name = symbolName, let symbol = NSImage(systemSymbolName: name, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold)) else {
            return text.draw(at: NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2))
        }
        let tinted = NSImage(size: symbol.size, flipped: false) { rect in symbol.draw(in: rect); colour.set(); rect.fill(using: .sourceAtop); return true }
        let gap: CGFloat = 2, total = tinted.size.height + gap + size.height
        let iconY = flipped ? face.midY - total / 2 : face.midY + total / 2 - tinted.size.height
        tinted.draw(in: NSRect(x: face.midX - tinted.size.width / 2, y: iconY, width: tinted.size.width, height: tinted.size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let textY = flipped ? iconY + tinted.size.height + gap : iconY - gap - size.height
        text.draw(at: NSPoint(x: face.midX - size.width / 2, y: textY))
    }
}

/// Puts a Deluge pad cell into `button`, keeping its title, target, action and tag.
/// - Returns: the cell, for further configuration.
@discardableResult func applyDelugePad(_ button: NSButton, fontSize: CGFloat = 12, symbol: String? = nil) -> DelugePadCell {
    let cell = DelugePadCell(); cell.fontSize = fontSize; cell.symbolName = symbol
    applyOctaCell(button, cell)
    return cell
}

/// The red LED behind the Deluge's lit SYNTH / KIT / MIDI / CV buttons.
let delugeRed = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.13, alpha: 1)

/// A small round rubber button with its label underneath, like SYNTH / KIT / MIDI / CV beside the Deluge's display:
/// grey while off, red while lit.
final class DelugeRoundKeyCell: NSButtonCell, HardwareLitCell {
    var lit = false
    static let diameter: CGFloat = 16

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let flipped = controlView.isFlipped, down: CGFloat = flipped ? 1 : -1, size = Self.diameter
        let body = NSRect(x: (cellFrame.midX - size / 2).rounded(), y: flipped ? cellFrame.minY + 1 : cellFrame.maxY - 1 - size,
                          width: size, height: size)
        let face = isHighlighted ? body.offsetBy(dx: 0, dy: down) : body
        let alpha: CGFloat = isEnabled ? 1 : 0.45
        NSColor(white: 0, alpha: 0.6).setFill()
        NSBezierPath(ovalIn: body.insetBy(dx: -1.5, dy: -1.5).offsetBy(dx: 0, dy: down * 1.5)).fill()
        let cap = NSBezierPath(ovalIn: face)
        if lit {
            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow(); glow.shadowColor = delugeRed.withAlphaComponent(0.85 * alpha); glow.shadowBlurRadius = 7; glow.set()
            delugeRed.withAlphaComponent(alpha).setFill(); cap.fill()
            NSGraphicsContext.restoreGraphicsState()
            // The LED shines through the rubber: hottest in the middle.
            NSGradient(starting: NSColor(srgbRed: 1, green: 0.72, blue: 0.6, alpha: alpha), ending: delugeRed.withAlphaComponent(0))?
                .draw(in: cap, relativeCenterPosition: .zero)
        } else {
            NSGradient(starting: NSColor(white: isHighlighted ? 0.5 : 0.66, alpha: alpha), ending: NSColor(white: 0.44, alpha: alpha))?
                .draw(in: cap, angle: flipped ? 90 : -90)
        }
        NSColor(white: 0, alpha: 0.45).setStroke(); cap.lineWidth = 1; cap.stroke()
        let text = NSAttributedString(string: title, attributes: [
            .font: delugeFont(9, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent((lit ? 0.95 : 0.6) * alpha), .kern: 0.8])
        let textSize = text.size()
        let textY = flipped ? body.maxY + 4 : body.minY - 4 - textSize.height
        text.draw(at: NSPoint(x: cellFrame.midX - textSize.width / 2, y: textY))
    }
}

/// Puts a round Deluge key into `button`, keeping its title, target, action and tag.
func applyDelugeRoundKey(_ button: NSButton) {
    applyOctaCell(button, DelugeRoundKeyCell())
    button.setAccessibilityLabel(button.title)
}

/// A status LED with a label. `color == nil` means the state is unknown: the LED is drawn hollow.
final class DelugeLamp: NSView {
    var title: String { didSet { needsDisplay = true; setAccessibilityLabel(title) } }
    var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }
    var color: NSColor? = delugeLED { didSet { needsDisplay = true } }
    /// Label font; nil = the Deluge font (the Octatrack sampler sets its pixel font).
    var titleFont: NSFont?
    init(_ title: String) { self.title = title; super.init(frame: .zero); setAccessibilityElement(true); setAccessibilityRole(.staticText) }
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
        let text = NSAttributedString(string: title, attributes: [.font: titleFont ?? delugeFont(10, weight: .semibold),
                                                                  .foregroundColor: delugeCream.withAlphaComponent(lit ? 0.95 : 0.55), .kern: 0.6])
        text.draw(at: NSPoint(x: dot.maxX + 6, y: bounds.midY - text.size().height / 2))
    }
}

/// Matrix geometry, in points.
enum DelugeMatrixMetrics {
    static let headerHeight: CGFloat = 16
    static let rowHeight: CGFloat = 20
    static let nameWidth: CGFloat = 170
    static let cellWidth: CGFloat = 32
    static let cellGap: CGFloat = 4
    static let mixGap: CGFloat = 14
    /// Left edge of USB channel `channel` (0-based).
    static func cellX(_ channel: Int) -> CGFloat { nameWidth + CGFloat(channel) * (cellWidth + cellGap) }
    /// Left edge of the per-track Main Mix column.
    static var mixX: CGFloat { cellX(UsbChannelCount.deluge) - cellGap + mixGap }
    static func height(rows: Int) -> CGFloat { headerHeight + CGFloat(rows) * rowHeight }
}

enum UsbChannelCount { static let deluge = 8 }

/// The loaded song's USB routing as the firmware reports it, one row per track: a lit cell per mono channel,
/// a joined bar per stereo pair, and the track's own Main Mix flag (still heard on the Deluge's outputs).
/// Read only: clicking a routed cell only chooses what this Mac monitors.
final class DelugeRoutingMatrix: NSView {
    var tracks: [DelugeTrack] = [] { didSet { needsDisplay = true; updateAccessibility() } }
    /// Main Mix on USB 1–2 (global setting): destinations there are silent, drawn amber and hollow.
    var mainMixOnUsb = false { didSet { needsDisplay = true } }
    /// Zero-based USB channels this Mac is monitoring, ringed.
    var monitored: Set<Int> = [] { didSet { if monitored != oldValue { needsDisplay = true } } }
    var onPick: ((DelugeRoute) -> Void)?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let m = DelugeMatrixMetrics.self
        let header: [NSAttributedString.Key: Any] = [.font: delugeFont(9, weight: .semibold), .foregroundColor: delugeCream.withAlphaComponent(0.5), .kern: 0.6]
        NSAttributedString(string: "TRACK", attributes: header).draw(at: NSPoint(x: 0, y: 1))
        for channel in 0..<UsbChannelCount.deluge {
            let label = NSAttributedString(string: "\(channel + 1)", attributes: header)
            label.draw(at: NSPoint(x: m.cellX(channel) + (m.cellWidth - label.size().width) / 2, y: 1))
            if monitored.contains(channel) {
                delugeLED.setFill(); NSRect(x: m.cellX(channel) + 6, y: m.headerHeight - 3, width: m.cellWidth - 12, height: 2).fill()
            }
        }
        NSAttributedString(string: "MIX", attributes: header).draw(at: NSPoint(x: m.mixX, y: 1))
        for (row, track) in tracks.enumerated() { drawRow(track, top: m.headerHeight + CGFloat(row) * m.rowHeight) }
    }

    private func drawRow(_ track: DelugeTrack, top: CGFloat) {
        let m = DelugeMatrixMetrics.self
        let named = !track.name.isEmpty
        let name = NSAttributedString(string: named ? track.name : "Track \(track.index + 1)",
                                      attributes: [.font: delugeFont(11, weight: named ? .medium : .regular),
                                                   .foregroundColor: delugeCream.withAlphaComponent(named ? 0.92 : 0.55)])
        let nameBox = NSRect(x: 0, y: top + 3, width: m.nameWidth - 44, height: 15)
        name.draw(with: nameBox, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let type = NSAttributedString(string: track.type.uppercased(), attributes: [.font: delugeFont(8, weight: .semibold), .foregroundColor: delugeCream.withAlphaComponent(0.4)])
        type.draw(at: NSPoint(x: m.nameWidth - 40, y: top + 5))
        for channel in 0..<UsbChannelCount.deluge { cellPath(NSRect(x: m.cellX(channel), y: top + 4, width: m.cellWidth, height: 12)).fillDark() }
        for pair in 0..<UsbChannelCount.deluge / 2 where track.usb & (1 << (pair + 9)) != 0 {
            let rect = NSRect(x: m.cellX(pair * 2), y: top + 4, width: m.cellWidth * 2 + m.cellGap, height: 12)
            drawRoute(rect, silenced: mainMixOnUsb && pair == 0)
        }
        for channel in 0..<UsbChannelCount.deluge where track.usb & (1 << (channel + 1)) != 0 {
            drawRoute(NSRect(x: m.cellX(channel) + 4, y: top + 6, width: m.cellWidth - 8, height: 8), silenced: mainMixOnUsb && channel < 2)
        }
        let mix = NSRect(x: m.mixX + 6, y: top + 6, width: 8, height: 8)
        if track.usb & 1 != 0 { delugeCream.setFill(); NSBezierPath(ovalIn: mix).fill() }
        else { NSColor(white: 1, alpha: 0.25).setStroke(); NSBezierPath(ovalIn: mix).stroke() }
    }

    private func cellPath(_ rect: NSRect) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3) }

    private func drawRoute(_ rect: NSRect, silenced: Bool) {
        let path = cellPath(rect)
        if silenced { delugeAmber.setStroke(); path.lineWidth = 1.2; path.stroke(); return }
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow(); glow.shadowColor = delugeLED.withAlphaComponent(0.6); glow.shadowBlurRadius = 4; glow.set()
        delugeLED.setFill(); path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The route under `point`, if the track there is heard on it (mono cells win over the pair bar behind them).
    func route(at point: NSPoint) -> DelugeRoute? {
        let m = DelugeMatrixMetrics.self
        let row = Int((point.y - m.headerHeight) / m.rowHeight)
        guard point.y >= m.headerHeight, tracks.indices.contains(row) else { return nil }
        let routes = delugeRoutes(usb: tracks[row].usb, mainMix: mainMixOnUsb)
        guard let channel = (0..<UsbChannelCount.deluge).first(where: { point.x >= m.cellX($0) && point.x < m.cellX($0) + m.cellWidth + m.cellGap }) else { return nil }
        return routes.first { !$0.stereo && $0.channel == channel } ?? routes.first { $0.stereo && $0.channel / 2 == channel / 2 }
    }

    override func mouseDown(with event: NSEvent) {
        if let route = route(at: convert(event.locationInWindow, from: nil)) { onPick?(route) }
    }

    private func updateAccessibility() {
        setAccessibilityElement(true); setAccessibilityRole(.list)
        let lines = tracks.map { track -> String in
            let routes = delugeRoutes(usb: track.usb, mainMix: mainMixOnUsb)
            let destinations = routes.isEmpty ? "not on USB" : routes.map { $0.stereo ? "USB \($0.channel + 1)–\($0.channel + 2)" : "USB \($0.channel + 1)" }.joined(separator: ", ")
            return "\(track.name.isEmpty ? "Track \(track.index + 1)" : track.name): \(destinations)"
        }
        setAccessibilityLabel("Deluge track routing. " + lines.joined(separator: "; "))
    }
}

private extension NSBezierPath {
    func fillDark() { NSColor(white: 0, alpha: 0.3).setFill(); fill(); NSColor(white: 1, alpha: 0.06).setStroke(); lineWidth = 1; stroke() }
}
