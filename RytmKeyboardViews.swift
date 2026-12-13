import Cocoa

/// Views of the Rytm keyboard control (KeyboardVisualFeedback): the SEQUENCER layer's trig strip and the ⌥ key hints.
/// Neither changes the panel's own look; both appear only while their feature is in use.

/// 16 trig keys of the local step editor for the editing track. Lit = trig, white ring = held, yellow dot = p-lock.
/// Clicks go through the same dispatcher as the trig keys.
final class RytmTrigStripView: NSView {
    static let height: CGFloat = 62
    struct Cell: Equatable { var on = false, held = false, locked = false, accent = false, conditioned = false }
    var cells = [Cell](repeating: Cell(), count: 16) { didSet { needsDisplay = true } }
    var header = "" { didSet { needsDisplay = true } }
    /// Key legends shown while ⌥ hints are up; nil otherwise.
    var keyHints: [String]? { didSet { needsDisplay = true } }
    var onTrig: ((Int, Bool) -> Void)?
    private var pressed: Int?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func cellRect(_ index: Int) -> NSRect {
        let gap: CGFloat = 4, group: CGFloat = 8, top: CGFloat = 20
        let width = (bounds.width - 15 * gap - 3 * group) / 16
        let x = CGFloat(index) * (width + gap) + CGFloat(index / 4) * group
        return NSRect(x: x, y: top, width: width, height: bounds.height - top - 2)
    }
    override func draw(_ dirtyRect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: panelFont(10), .foregroundColor: NSColor.secondaryLabelColor]
        (panelPixelText(header) as NSString).draw(at: NSPoint(x: 2, y: 2), withAttributes: attributes)
        for (index, cell) in cells.enumerated() {
            let rect = cellRect(index)
            let body = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            (cell.on ? NSColor(srgbRed: 0.86, green: 0.16, blue: 0.10, alpha: 1) : NSColor(white: 0.16, alpha: 1)).setFill(); body.fill()
            if cell.held { NSColor.white.setStroke(); body.lineWidth = 2; body.stroke() }
            if cell.locked { NSColor.systemYellow.setFill(); NSBezierPath(ovalIn: NSRect(x: rect.maxX - 9, y: rect.minY + 4, width: 5, height: 5)).fill() }
            if cell.accent { NSColor.white.setFill(); NSRect(x: rect.minX + 4, y: rect.maxY - 6, width: rect.width - 8, height: 2).fill() }
            if cell.conditioned { NSColor.systemTeal.setFill(); NSBezierPath(ovalIn: NSRect(x: rect.minX + 4, y: rect.minY + 4, width: 5, height: 5)).fill() }
            let label = keyHints.flatMap { index < $0.count ? $0[index] : nil } ?? String(index + 1)
            let text = NSAttributedString(string: label, attributes: [.font: panelFont(keyHints == nil ? 9 : 11), .foregroundColor: keyHints == nil ? NSColor(white: 1, alpha: 0.45) : NSColor.systemYellow])
            text.draw(at: NSPoint(x: rect.midX - text.size().width / 2, y: rect.midY - text.size().height / 2))
        }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = (0..<16).first(where: { cellRect($0).contains(point) }) else { return }
        pressed = index; onTrig?(index, true)
    }
    override func mouseUp(with event: NSEvent) { if let index = pressed { pressed = nil; onTrig?(index, false) } }
}

/// Key legends drawn over the controls while ⌥ is held (and the "Locate" ring from the reference). Never takes clicks.
final class RytmKeyHintOverlay: NSView {
    var hints: [(rect: NSRect, text: String)] = [] { didSet { needsDisplay = true } }
    var ring: NSRect? { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        for hint in hints {
            let text = NSAttributedString(string: hint.text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold), .foregroundColor: NSColor.black])
            let size = text.size()
            let tag = NSRect(x: hint.rect.midX - size.width / 2 - 4, y: hint.rect.midY - size.height / 2 - 1, width: size.width + 8, height: size.height + 2)
            NSColor.systemYellow.withAlphaComponent(0.92).setFill(); NSBezierPath(roundedRect: tag, xRadius: 3, yRadius: 3).fill()
            text.draw(at: NSPoint(x: tag.minX + 4, y: tag.minY + 1))
        }
        if let ring {
            let path = NSBezierPath(roundedRect: ring.insetBy(dx: -4, dy: -4), xRadius: 6, yRadius: 6)
            NSColor.systemYellow.setStroke(); path.lineWidth = 3; path.stroke()
        }
    }
}
