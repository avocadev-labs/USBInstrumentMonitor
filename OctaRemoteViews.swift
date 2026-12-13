import Cocoa

/// The crossfader: a horizontal slot with a white cap; reports 0 (scene A) … 127 (scene B).
final class OctaRemoteFader: NSView {
    var value = 0 { didSet { needsDisplay = true } }
    var onChange: ((Int) -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var slot: NSRect { bounds.insetBy(dx: 14, dy: bounds.height / 2 - 3) }
    private func move(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let newValue = max(0, min(127, Int(((x - slot.minX) / slot.width * 127).rounded())))
        guard newValue != value else { return }
        value = newValue; onChange?(newValue)
    }
    override func mouseDown(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 1).setFill(); NSBezierPath(roundedRect: slot, xRadius: 3, yRadius: 3).fill()
        for step in 0...16 {
            let x = slot.minX + slot.width * CGFloat(step) / 16
            NSColor(white: 1, alpha: step % 4 == 0 ? 0.35 : 0.15).setFill()
            NSRect(x: x - 0.5, y: slot.minY - 10, width: 1, height: 6).fill()
        }
        let x = slot.minX + slot.width * CGFloat(value) / 127
        let cap = NSRect(x: x - 9, y: bounds.minY + 4, width: 18, height: bounds.height - 8)
        NSGraphicsContext.saveGraphicsState()
        let drop = NSShadow(); drop.shadowColor = NSColor(white: 0, alpha: 0.8); drop.shadowBlurRadius = 3; drop.set()
        NSGradient(starting: NSColor(white: 0.95, alpha: 1), ending: NSColor(white: 0.7, alpha: 1))?
            .draw(in: NSBezierPath(roundedRect: cap, xRadius: 3, yRadius: 3), angle: 0)
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0.2, alpha: 1).setFill(); NSRect(x: cap.midX - 1, y: cap.minY + 4, width: 2, height: cap.height - 8).fill()
    }
}

/// The LCD: what the remote knows about the selected track, drawn like the MKII's screen.
final class OctaRemoteScreen: NSView {
    struct Content {
        var header = ""
        var page = OctaRemotePage.src
        var values: [Int?] = Array(repeating: nil, count: 6)
        var footer = ""
        /// IN / OUT / CLK lamps: a message in, out or a clock tick within `lampHold`.
        var lamps = (input: false, output: false, clock: false)
        /// MON view: monitor lines (oldest first) in place of the page values; nil = page values.
        var monitor: [String]?
    }
    /// How long a lamp stays lit after traffic.
    static let lampHold: TimeInterval = 0.15
    var content = Content() { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    private let ink = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.95, alpha: 1)
    private func draw(_ text: String, size: CGFloat, at point: NSPoint, dim: Bool = false) {
        NSAttributedString(string: panelPixelText(text), attributes: [.font: panelFont(size), .foregroundColor: ink.withAlphaComponent(dim ? 0.45 : 1)])
            .draw(at: point)
    }
    override func draw(_ dirtyRect: NSRect) {
        let glass = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        NSColor(white: 0.01, alpha: 1).setFill(); glass.fill()
        NSColor(white: 1, alpha: 0.12).setStroke(); glass.lineWidth = 1; glass.stroke()
        let inner = bounds.insetBy(dx: 12, dy: 10)
        draw(content.header, size: 15, at: NSPoint(x: inner.minX, y: inner.minY))
        draw(content.page.title, size: 15, at: NSPoint(x: inner.maxX - 34, y: inner.minY))
        NSColor(white: 1, alpha: 0.3).setFill(); NSRect(x: inner.minX, y: inner.minY + 24, width: inner.width, height: 1).fill()
        if let lines = content.monitor {
            let rows = Int((inner.height - 32 - 18) / 12)
            let shown = lines.suffix(rows)
            if shown.isEmpty { draw("NO MIDI YET", size: 10, at: NSPoint(x: inner.minX, y: inner.minY + 30), dim: true) }
            for (row, line) in shown.enumerated() {
                draw(line, size: 10, at: NSPoint(x: inner.minX, y: inner.minY + 30 + CGFloat(row) * 12), dim: !line.hasPrefix("IN"))
            }
        } else {
            let cellWidth = inner.width / 3, labels = content.page.knobLabels
            for knob in 0..<6 {
                let origin = NSPoint(x: inner.minX + CGFloat(knob % 3) * cellWidth, y: inner.minY + 32 + CGFloat(knob / 3) * 40)
                draw(labels[knob], size: 10, at: origin, dim: true)
                draw(content.values[knob].map(String.init) ?? "--", size: 15, at: NSPoint(x: origin.x, y: origin.y + 14), dim: content.values[knob] == nil)
            }
        }
        let footerY = inner.maxY - 14
        // The lamps take the right 84 pt; a longer footer is cut rather than drawn under them.
        var footer = content.footer
        while footer.count > 1, NSAttributedString(string: panelPixelText(footer), attributes: [.font: panelFont(10)]).size().width > inner.width - 92 {
            footer = String(footer.dropLast(2)) + "…"
        }
        draw(footer, size: 10, at: NSPoint(x: inner.minX, y: footerY), dim: true)
        for (index, (title, lit)) in [("IN", content.lamps.input), ("OUT", content.lamps.output), ("CLK", content.lamps.clock)].enumerated() {
            draw(title, size: 10, at: NSPoint(x: inner.maxX - 84 + CGFloat(index) * 28, y: footerY), dim: !lit)
        }
    }
}
