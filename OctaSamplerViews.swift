import Cocoa

// Octatrack SAMPLER tab: the waveform with its slices and the horizontal slice chain, drawn in the panel's hardware look.

/// Lays the sampler workspace out top-down.
final class OctaFlippedView: NSView { override var isFlipped: Bool { true } }

private let octaScreenColor = NSColor(srgbRed: 0.055, green: 0.055, blue: 0.06, alpha: 1)
private let octaWaveColor = NSColor(white: 0.72, alpha: 1)

/// Draws `text` in the pixel font, truncated to `width`.
private func drawOctaText(_ text: String, at point: NSPoint, width: CGFloat, size: CGFloat = 10, color: NSColor) {
    let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
    let attributes: [NSAttributedString.Key: Any] = [.font: panelFont(size), .foregroundColor: color, .paragraphStyle: style]
    NSAttributedString(string: panelPixelText(text), attributes: attributes).draw(in: NSRect(x: point.x, y: point.y, width: width, height: size + 6))
}

/// Mirrored peak bars, one per value, across `rect`.
private func drawOctaPeaks(_ peaks: [Float], in rect: NSRect, color: (Int) -> NSColor) {
    guard !peaks.isEmpty else { return }
    let step = rect.width / CGFloat(peaks.count)
    for (index, peak) in peaks.enumerated() {
        let height = max(1, CGFloat(peak) * rect.height)
        color(index).setFill()
        NSRect(x: rect.minX + CGFloat(index) * step, y: rect.midY - height / 2, width: max(0.5, step - 0.25), height: height).fill()
    }
}

/// The loaded source's waveform. Click selects a slice (and auditions it), Shift-click selects a range, ⌘-click toggles,
/// double-click adds the selection to the chain.
/// The SAMPLER waveform, sliced the Avocado.wav way: hover + 1–9 cuts that many equal slices from the mouse to the end,
/// ⌥-click cuts at the mouse (⌥-click on a marker removes it), drag a marker to move it, wheel zooms, ⇧-wheel scrolls.
/// Click plays a slice, Shift / ⌘ select, double-click adds to the chain.
final class OctaWaveformView: NSView {
    private var mono: [Float] = []
    var slices: [Slice] = [] { didSet { needsDisplay = true } }
    /// Indices into `slices`.
    var selected: Set<Int> = [] { didSet { needsDisplay = true } }
    /// Frame of the playhead in the source; nil when nothing from this source plays.
    var playhead: Int? { didSet { if playhead != oldValue { needsDisplay = true } } }
    var placeholder = "SELECT A SAMPLE" { didSet { needsDisplay = true } }
    var onSelect: ((_ selection: Set<Int>, _ clicked: Int) -> Void)?
    var onAdd: ((Set<Int>) -> Void)?
    /// The slices were edited by hand (cut, merge, marker drag, 1–9); passes a short status line.
    var onEdit: ((String) -> Void)?
    private var anchor: Int?
    private var zoom: CGFloat = 1
    /// Left edge of the visible window as a fraction of the file.
    private var offset: CGFloat = 0
    private var hoverX: CGFloat?
    private var draggedMarker: Int?
    private var peakCache: (key: [CGFloat], peaks: [Float]) = ([], [])
    private var total: Int { mono.count }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// Physical key codes for 1–9 (top row and keypad), so a Hebrew layout works too.
    private static let digitKeys: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
                                                   83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9]
    private static let markerTolerance: CGFloat = 4

    func setSource(mono samples: [Float]) {
        mono = samples; anchor = nil; zoom = 1; offset = 0; peakCache = ([], [])
        needsDisplay = true
    }
    private func x(of frame: Int) -> CGFloat {
        total > 0 ? (CGFloat(frame) / CGFloat(total) - offset) * zoom * bounds.width : 0
    }
    private func frame(atX x: CGFloat) -> Int {
        Int((min(max(offset + x / max(bounds.width, 1) / zoom, 0), 1) * CGFloat(total)).rounded())
    }
    private var visibleRange: Range<Int> {
        let lower = Int(offset * CGFloat(total)), upper = min(total, Int(((offset + 1 / zoom) * CGFloat(total)).rounded(.up)))
        return lower..<max(lower, upper)
    }
    private func sliceIndex(at point: NSPoint) -> Int? {
        guard total > 0 else { return nil }
        let frame = frame(atX: point.x)
        return slices.firstIndex { frame >= $0.start && frame < $0.end }
    }
    private func marker(at x: CGFloat) -> Int? {
        let tolerance = Int(Self.markerTolerance / max(bounds.width, 1) / zoom * CGFloat(total))
        return OctaSliceEdit.marker(near: frame(atX: x), in: slices, tolerance: max(1, tolerance))
    }
    private func visiblePeaks() -> [Float] {
        let key = [zoom, offset, bounds.width, CGFloat(total)]
        if peakCache.key != key { peakCache = (key, octaPeaks(mono, range: visibleRange, count: max(1, Int(bounds.width) * 2))) }
        return peakCache.peaks
    }
    private func edited(_ next: [Slice]?, _ status: String) {
        guard let next else { NSSound.beep(); return }
        slices = next; selected = []; anchor = nil
        onEdit?(status)
    }

    override func draw(_ dirtyRect: NSRect) {
        let screen = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        octaScreenColor.setFill(); screen.fill()
        NSColor(white: 1, alpha: 0.12).setStroke(); screen.stroke()
        guard total > 0 else {
            drawOctaText(placeholder, at: NSPoint(x: 12, y: bounds.midY - 8), width: bounds.width - 24, color: NSColor(white: 1, alpha: 0.35))
            return
        }
        NSGraphicsContext.saveGraphicsState()
        screen.addClip()
        for index in selected where slices.indices.contains(index) {
            octaOrange.withAlphaComponent(0.16).setFill()
            NSRect(x: x(of: slices[index].start), y: 1, width: x(of: slices[index].end) - x(of: slices[index].start), height: bounds.height - 2).fill()
        }
        let selectedRanges = selected.compactMap { slices.indices.contains($0) ? slices[$0].start..<slices[$0].end : nil }
        let peaks = visiblePeaks(), first = visibleRange.lowerBound
        let framesPerPeak = Double(visibleRange.count) / Double(max(1, peaks.count))
        drawOctaPeaks(peaks, in: bounds.insetBy(dx: 0, dy: 18)) { index in
            let frame = first + Int(Double(index) * framesPerPeak)
            return selectedRanges.contains { $0.contains(frame) } ? octaOrange : octaWaveColor
        }
        for (index, slice) in slices.enumerated() {
            let left = x(of: slice.start), right = x(of: slice.end)
            guard right >= 0, left <= bounds.width else { continue }
            NSColor(white: 1, alpha: index == draggedMarker ? 0.9 : 0.28).setFill(); NSRect(x: left, y: 0, width: 1, height: bounds.height).fill()
            if right - left > 16 {
                drawOctaText(String(index + 1), at: NSPoint(x: max(left, 0) + 3, y: 2), width: right - max(left, 0) - 4,
                             color: selected.contains(index) ? octaOrange : NSColor(white: 1, alpha: 0.5))
            }
        }
        if let hoverX {
            octaOrange.withAlphaComponent(0.55).setFill(); NSRect(x: hoverX, y: 0, width: 1, height: bounds.height).fill()
        }
        if let playhead {
            octaReadyGreen.setFill(); NSRect(x: x(of: playhead), y: 0, width: 1.5, height: bounds.height).fill()
        }
        if zoom > 1 {
            drawOctaText(String(format: "×%.0f", zoom), at: NSPoint(x: bounds.width - 40, y: bounds.height - 16), width: 36,
                         color: NSColor(white: 1, alpha: 0.4))
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) {
        // Take the digit keys while the mouse is here, but never from a field being typed in.
        if !(window?.firstResponder is NSText) { window?.makeFirstResponder(self) }
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoverX = total > 0 ? point.x : nil
        needsDisplay = true
        (marker(at: point.x) != nil ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
    }
    override func mouseExited(with event: NSEvent) {
        hoverX = nil; needsDisplay = true
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), flags = event.modifierFlags
        guard total > 0 else { return }
        if flags.contains(.option) {
            if let index = marker(at: point.x) { return edited(OctaSliceEdit.merge(slices, into: index), "Marker removed") }
            let frame = frame(atX: point.x)
            return edited(OctaSliceEdit.split(slices, at: frame), "Cut at \(frame)")
        }
        if let index = marker(at: point.x) { draggedMarker = index; return }
        guard let index = sliceIndex(at: point) else { return }
        if event.clickCount == 2 { onAdd?(selected.isEmpty ? [index] : selected); return }
        if flags.contains(.shift), let anchor {
            selected = Set(min(anchor, index)...max(anchor, index))
        } else if flags.contains(.command) {
            if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
            anchor = index
        } else {
            selected = [index]; anchor = index
        }
        onSelect?(selected, index)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let draggedMarker else { return }
        let point = convert(event.locationInWindow, from: nil)
        hoverX = point.x
        slices = OctaSliceEdit.moveStart(slices, of: draggedMarker, to: frame(atX: point.x))
    }
    override func mouseUp(with event: NSEvent) {
        guard let index = draggedMarker else { return }
        draggedMarker = nil
        edited(slices, "Marker \(index + 1) moved")
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock]).isEmpty
        guard plain, let count = Self.digitKeys[event.keyCode], let hoverX, total > 0 else { return super.keyDown(with: event) }
        guard !event.isARepeat else { return }
        let next = OctaSliceEdit.equal(from: frame(atX: hoverX), count: count, total: total)
        edited(next.isEmpty ? nil : next, "\(next.count) equal slice\(next.count == 1 ? "" : "s") from the mouse")
    }

    override func scrollWheel(with event: NSEvent) {
        guard total > 0 else { return }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if event.modifierFlags.contains(.shift) || abs(dx) > abs(dy) {
            let delta = abs(dx) > abs(dy) ? dx : dy
            offset = min(max(offset - delta / max(bounds.width, 1) / zoom, 0), 1 - 1 / zoom)
        } else if dy != 0 {
            let point = convert(event.locationInWindow, from: nil)
            let anchor = offset + point.x / max(bounds.width, 1) / zoom
            zoom = min(max(zoom * exp(dy * 0.02), 1), 512)
            offset = min(max(anchor - point.x / max(bounds.width, 1) / zoom, 0), 1 - 1 / zoom)
        }
        needsDisplay = true
    }
    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let anchor = offset + point.x / max(bounds.width, 1) / zoom
        zoom = min(max(zoom * (1 + event.magnification), 1), 512)
        offset = min(max(anchor - point.x / max(bounds.width, 1) / zoom, 0), 1 - 1 / zoom)
        needsDisplay = true
    }
}

/// Horizontal chain of slice blocks, like an FX chain. Click / Shift / ⌘ select, drag reorders the selection,
/// each block has audition and remove buttons; Delete removes the selection, ⌘D duplicates, ⌘A selects all.
final class OctaChainStripView: NSView {
    static let blockSize = NSSize(width: 100, height: 84)
    static let gap: CGFloat = 8
    static let inset: CGFloat = 6
    var blocks: [OctaChainBlock] = [] { didSet { resize(); needsDisplay = true } }
    var selected: Set<UUID> = [] { didSet { needsDisplay = true } }
    /// Block being heard during Play Chain.
    var playingIndex: Int? { didSet { if playingIndex != oldValue { needsDisplay = true; if let playingIndex { scrollToVisible(frameOf(playingIndex)) } } } }
    var onSelectionChange: ((Set<UUID>) -> Void)?
    var onAudition: ((Int) -> Void)?
    var onRemove: ((Int) -> Void)?
    var onMove: ((_ ids: Set<UUID>, _ destination: Int) -> Void)?
    var onDelete: (() -> Void)?
    var onDuplicate: (() -> Void)?
    private var anchor: Int?
    private var pressedIndex: Int?
    private var pressPoint = NSPoint.zero
    private var dropIndex: Int? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func frameOf(_ index: Int) -> NSRect {
        NSRect(x: Self.inset + CGFloat(index) * (Self.blockSize.width + Self.gap), y: Self.inset, width: Self.blockSize.width, height: Self.blockSize.height)
    }
    private func playRect(_ block: NSRect) -> NSRect { NSRect(x: block.minX + 4, y: block.maxY - 20, width: 18, height: 16) }
    private func removeRect(_ block: NSRect) -> NSRect { NSRect(x: block.maxX - 22, y: block.maxY - 20, width: 18, height: 16) }
    /// Keeps the strip at least as wide as its scroll view so empty space still takes clicks.
    func resize() {
        let visible = enclosingScrollView?.contentSize.width ?? frame.width
        let needed = Self.inset * 2 + CGFloat(blocks.count) * (Self.blockSize.width + Self.gap)
        setFrameSize(NSSize(width: max(visible, needed), height: Self.blockSize.height + Self.inset * 2))
    }
    private func index(at point: NSPoint) -> Int? { blocks.indices.first { frameOf($0).contains(point) } }
    /// Insertion index nearest to `x` (0…count).
    private func insertion(at x: CGFloat) -> Int {
        max(0, min(blocks.count, Int(((x - Self.inset) / (Self.blockSize.width + Self.gap)).rounded())))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !blocks.isEmpty else {
            drawOctaText("SELECT SLICES ON THE WAVEFORM, THEN ADD TO CHAIN", at: NSPoint(x: 12, y: bounds.midY - 8),
                         width: bounds.width - 24, color: NSColor(white: 1, alpha: 0.35))
            return
        }
        for (index, block) in blocks.enumerated() where frameOf(index).intersects(dirtyRect) {
            drawBlock(block, index: index, in: frameOf(index))
        }
        if let dropIndex {
            let x = dropIndex < blocks.count ? frameOf(dropIndex).minX - Self.gap / 2 : frameOf(blocks.count - 1).maxX + Self.gap / 2
            octaOrange.setFill(); NSRect(x: x - 1.5, y: 2, width: 3, height: bounds.height - 4).fill()
        }
    }
    private func drawBlock(_ block: OctaChainBlock, index: Int, in rect: NSRect) {
        let isSelected = selected.contains(block.id), isPlaying = playingIndex == index
        let body = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        if isSelected || isPlaying {
            let glow = NSShadow(); glow.shadowColor = (isPlaying ? octaReadyGreen : octaOrange).withAlphaComponent(0.7)
            glow.shadowBlurRadius = 6; glow.shadowOffset = .zero; glow.set()
        }
        NSGradient(starting: NSColor(white: 0.2, alpha: 1), ending: NSColor(white: 0.12, alpha: 1))?.draw(in: body, angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        (isPlaying ? octaReadyGreen : isSelected ? octaOrange : NSColor(white: 1, alpha: 0.14)).setStroke()
        body.lineWidth = isSelected || isPlaying ? 2 : 1; body.stroke()
        let accent = isSelected ? octaOrange : NSColor(white: 0.86, alpha: 1)
        drawOctaText(String(format: "%02d", index + 1), at: NSPoint(x: rect.minX + 7, y: rect.minY + 4), width: 30, size: 15, color: accent)
        drawOctaText("S\(block.slice)", at: NSPoint(x: rect.maxX - 34, y: rect.minY + 6), width: 30, color: NSColor(white: 1, alpha: 0.55))
        drawOctaText(block.name, at: NSPoint(x: rect.minX + 7, y: rect.minY + 24), width: rect.width - 14, color: NSColor(white: 1, alpha: 0.8))
        let wave = NSRect(x: rect.minX + 7, y: rect.minY + 40, width: rect.width - 14, height: 20)
        octaScreenColor.setFill(); NSBezierPath(roundedRect: wave.insetBy(dx: -2, dy: -1), xRadius: 2, yRadius: 2).fill()
        drawOctaPeaks(block.peaks, in: wave) { _ in isPlaying ? octaReadyGreen : (isSelected ? octaOrange : octaWaveColor) }
        let play = playRect(rect), remove = removeRect(rect)
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: play.minX + 5, y: play.minY + 3)); triangle.line(to: NSPoint(x: play.minX + 5, y: play.maxY - 3))
        triangle.line(to: NSPoint(x: play.maxX - 4, y: play.midY)); triangle.close()
        (isPlaying ? octaReadyGreen : NSColor(white: 0.85, alpha: 1)).setFill(); triangle.fill()
        let cross = NSBezierPath(); cross.lineWidth = 1.5
        cross.move(to: NSPoint(x: remove.minX + 5, y: remove.minY + 4)); cross.line(to: NSPoint(x: remove.maxX - 5, y: remove.maxY - 4))
        cross.move(to: NSPoint(x: remove.maxX - 5, y: remove.minY + 4)); cross.line(to: NSPoint(x: remove.minX + 5, y: remove.maxY - 4))
        NSColor(white: 0.7, alpha: 1).setStroke(); cross.stroke()
        let seconds = Double(block.frames) / Double(max(1, block.sourceRate))
        drawOctaText(String(format: "%.2fS", seconds), at: NSPoint(x: rect.midX - 18, y: rect.maxY - 19), width: 40, color: NSColor(white: 1, alpha: 0.45))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        pressPoint = point; pressedIndex = nil
        guard let index = index(at: point) else {
            if !selected.isEmpty { selected = []; onSelectionChange?(selected) }
            return
        }
        let rect = frameOf(index)
        if playRect(rect).contains(point) { onAudition?(index); return }
        if removeRect(rect).contains(point) { onRemove?(index); return }
        let id = blocks[index].id, flags = event.modifierFlags
        if flags.contains(.shift), let anchor, blocks.indices.contains(anchor) {
            selected = Set(blocks[min(anchor, index)...max(anchor, index)].map(\.id))
        } else if flags.contains(.command) {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            anchor = index
        } else if !selected.contains(id) {
            selected = [id]; anchor = index
        }
        pressedIndex = index
        onSelectionChange?(selected)
    }
    override func mouseDragged(with event: NSEvent) {
        guard pressedIndex != nil, !selected.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard dropIndex != nil || hypot(point.x - pressPoint.x, point.y - pressPoint.y) > 4 else { return }
        autoscroll(with: event)
        dropIndex = insertion(at: point.x)
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressedIndex = nil; dropIndex = nil }
        if let dropIndex { onMove?(selected, dropIndex); return }
        // A plain click inside a multi-selection narrows it to that block once it is clear no drag follows.
        if let pressedIndex, event.modifierFlags.intersection([.shift, .command]).isEmpty, selected.count > 1 {
            selected = [blocks[pressedIndex].id]; anchor = pressedIndex; onSelectionChange?(selected)
        }
    }
    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        switch (event.keyCode, command, event.charactersIgnoringModifiers?.lowercased()) {
        case (51, _, _), (117, _, _): onDelete?()
        case (_, true, "d"): onDuplicate?()
        case (_, true, "a"): selected = Set(blocks.map(\.id)); onSelectionChange?(selected)
        default: super.keyDown(with: event)
        }
    }
}
