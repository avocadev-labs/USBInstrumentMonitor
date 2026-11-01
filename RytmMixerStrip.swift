import Cocoa

/// Mixer key lights: mute red, solo yellow, routing in the Rytm's white key light.
let rytmMuteRed = NSColor(srgbRed: 1, green: 0.26, blue: 0.2, alpha: 1)
let rytmSoloYellow = NSColor(srgbRed: 1, green: 0.82, blue: 0.16, alpha: 1)

/// A long-throw channel fader: recessed slot, ticks at 0 / 32 / 64 / 96 / 127 with unity brighter, and a dark cap with a
/// lit index line. Drag (Shift = fine), click the slot to jump, scroll to step, Option-click = unity.
final class RytmFader: NSControl {
    var value = 100 { didSet { if value != oldValue { needsDisplay = true } } }
    let maxValue = 127
    /// The level that means "as the Rytm leaves it" (100 on the machine and in the Mac mix).
    var unity = 100
    var lightColor = rytmWhite
    /// Called with every new value the user sets (not when `value` is assigned from code).
    var onChange: ((Int) -> Void)?
    static let capHeight: CGFloat = 18
    private var drag: (y: CGFloat, value: Int)?
    private var scrollRemainder: CGFloat = 0
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var travel: NSRect { bounds.insetBy(dx: 0, dy: Self.capHeight / 2 + 1) }
    private func y(for level: Int) -> CGFloat { travel.minY + CGFloat(level) / CGFloat(maxValue) * travel.height }
    private func level(at y: CGFloat) -> Int { Int(((y - travel.minY) / max(1, travel.height) * CGFloat(maxValue)).rounded()) }
    private func set(_ next: Int) {
        let clamped = min(max(next, 0), maxValue)
        guard clamped != value else { return }
        value = clamped; onChange?(clamped)
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        let slot = NSRect(x: bounds.midX - 3, y: travel.minY - 2, width: 6, height: travel.height + 4)
        NSColor(white: 0.02, alpha: alpha).setFill(); NSBezierPath(roundedRect: slot, xRadius: 3, yRadius: 3).fill()
        NSColor(white: 1, alpha: 0.12 * alpha).setStroke(); NSBezierPath(roundedRect: slot.insetBy(dx: 0.5, dy: 0.5), xRadius: 2.5, yRadius: 2.5).stroke()
        let capY = y(for: value)
        if isEnabled {
            lightColor.withAlphaComponent(0.5).setFill()
            NSRect(x: slot.midX - 1, y: slot.minY + 2, width: 2, height: max(0, capY - slot.minY - 2)).fill()
        }
        for tick in [0, 32, 64, 96, 127, unity] {
            let isUnity = tick == unity, length: CGFloat = isUnity ? 8 : 5
            NSColor(white: isUnity ? 0.85 : 0.45, alpha: alpha).setFill()
            for side in [slot.minX - 3 - length, slot.maxX + 3] { NSRect(x: side, y: y(for: tick).rounded() - 0.5, width: length, height: 1).fill() }
        }
        let capWidth = min(bounds.width - 2, 30)
        let cap = NSRect(x: bounds.midX - capWidth / 2, y: capY - Self.capHeight / 2, width: capWidth, height: Self.capHeight)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.7); shadow.shadowOffset = NSSize(width: 0, height: -2); shadow.shadowBlurRadius = 3; shadow.set()
        let capPath = NSBezierPath(roundedRect: cap, xRadius: 3, yRadius: 3)
        NSGradient(starting: NSColor(white: 0.17, alpha: alpha), ending: NSColor(white: 0.34, alpha: alpha))?.draw(in: capPath, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0, alpha: 0.9 * alpha).setStroke(); capPath.lineWidth = 1; capPath.stroke()
        NSColor(white: 1, alpha: 0.12 * alpha).setFill(); NSRect(x: cap.minX + 2, y: cap.maxY - 3, width: cap.width - 4, height: 1).fill()
        (isEnabled ? lightColor : NSColor(white: 0.6, alpha: 1)).withAlphaComponent(alpha).setFill()
        NSRect(x: cap.minX + 4, y: cap.midY - 1, width: cap.width - 8, height: 2).fill()
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.modifierFlags.contains(.option) { set(unity); return }
        let point = convert(event.locationInWindow, from: nil)
        if abs(point.y - y(for: value)) > Self.capHeight / 2 { set(level(at: point.y)) }
        drag = (point.y, value)
    }
    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, let drag else { return }
        let delta = convert(event.locationInWindow, from: nil).y - drag.y
        let scale: CGFloat = event.modifierFlags.contains(.shift) ? 0.25 : 1
        set(drag.value + Int((delta / max(1, travel.height) * CGFloat(maxValue) * scale).rounded()))
    }
    override func mouseUp(with event: NSEvent) { drag = nil }
    override func scrollWheel(with event: NSEvent) {
        guard isEnabled else { return }
        scrollRemainder += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 6 : event.scrollingDeltaY
        let steps = Int(scrollRemainder)
        guard steps != 0 else { return }
        scrollRemainder -= CGFloat(steps); set(value + steps)
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityValue() -> Any? { value }
    override func accessibilityPerformIncrement() -> Bool { set(value + 1); return true }
    override func accessibilityPerformDecrement() -> Bool { set(value - 1); return true }
}

/// A segmented LED meter, one column per channel (MAIN shows L and R): green, yellow from 75 %, red from 92 %, with a
/// peak segment that holds for a second.
final class RytmMeter: NSView {
    /// 0…1 per channel, already on the display curve; assigning redraws when a bar or a peak moved.
    var levels: [Double] = [0] {
        didSet {
            let now = ProcessInfo.processInfo.systemUptime
            let shownPeaks = peaks.map(\.level)
            if peaks.count != levels.count { peaks = levels.map { ($0, now) } }
            for (index, level) in levels.enumerated() {
                if level >= peaks[index].level || now - peaks[index].at > 1 { peaks[index] = (max(level, peaks[index].level - 0.04), level >= peaks[index].level ? now : peaks[index].at) }
            }
            if levels != oldValue || peaks.map(\.level) != shownPeaks { needsDisplay = true }
        }
    }
    private var peaks: [(level: Double, at: TimeInterval)] = [(0, 0)]
    override func draw(_ dirtyRect: NSRect) {
        let count = max(1, levels.count), gap: CGFloat = 2
        let columnWidth = (bounds.width - gap * CGFloat(count - 1)) / CGFloat(count)
        let segments = max(8, Int(bounds.height / 4)), pitch = bounds.height / CGFloat(segments)
        for (column, level) in levels.enumerated() {
            let x = CGFloat(column) * (columnWidth + gap)
            let peakSegment = Int(peaks[safe: column].map { $0.level * Double(segments) } ?? 0) - 1
            for segment in 0..<segments {
                let fraction = Double(segment + 1) / Double(segments)
                let colour: NSColor = fraction > 0.92 ? rytmMuteRed : fraction > 0.75 ? rytmSoloYellow : NSColor(srgbRed: 0.3, green: 0.95, blue: 0.3, alpha: 1)
                let lit = Double(segment) < level * Double(segments)
                (lit ? colour : segment == peakSegment && segment > 0 ? colour.withAlphaComponent(0.55) : NSColor(white: 1, alpha: 0.07)).setFill()
                NSRect(x: x, y: CGFloat(segment) * pitch, width: columnWidth, height: max(1, pitch - 1)).fill()
            }
        }
    }
}

/// One mixer channel strip: name and source, Mute / Solo keys, fader with meter, value readout, routing keys and (Machine
/// mode) the track's MIDI channel. Lays itself out for any size; the panel only sets its frame.
final class MixerStrip: NSView {
    let index: Int
    let title = NSTextField(labelWithString: "")
    let source = NSTextField(labelWithString: "")
    let mute = NSButton(title: "M", target: nil, action: nil)
    let solo = NSButton(title: "S", target: nil, action: nil)
    let fader = RytmFader()
    let meter = RytmMeter()
    let value = NSTextField(labelWithString: "100")
    /// Computer mode: one MAC key per voice. Machine mode: MAIN and FX (tags = row × 16 + track, as `routeClicked` reads them).
    private(set) var routeKeys: [NSButton] = []
    let channel = NSPopUpButton()
    private let showsChannel: Bool
    override var isFlipped: Bool { true }

    /// - Parameters:
    ///   - name / sourceText: the strip header ("BD", "USB 3").
    ///   - index: strip index = the link / local-mix index.
    ///   - controller: receives mute, solo, route and channel actions.
    ///   - routes: titles of the routing keys under the fader (tag = row × 16 + index).
    ///   - mutable / soloable: shows the Mute / Solo key; stereo: two meter columns; showsChannel: the MIDI channel menu.
    init(name: String, sourceText: String, index: Int, controller: RytmMixerPanel, routes: [String], mutable: Bool, soloable: Bool, stereo: Bool, showsChannel: Bool) {
        self.index = index; self.showsChannel = showsChannel
        super.init(frame: .zero)
        title.stringValue = octaPixelText(name); title.font = octaFont(15); title.alignment = .center
        source.stringValue = octaPixelText(sourceText); source.font = octaFont(10); source.alignment = .center; source.textColor = .secondaryLabelColor
        for (key, light, action) in [(mute, rytmMuteRed, #selector(RytmMixerPanel.muteChanged(_:))), (solo, rytmSoloYellow, #selector(RytmMixerPanel.soloChanged(_:)))] {
            let cell = OctaKeyCell(); cell.fontSize = 15; cell.lightColor = light
            applyOctaCell(key, cell); key.setButtonType(.pushOnPushOff)
            key.tag = index; key.target = controller; key.action = action
        }
        mute.toolTip = "Mute"; solo.toolTip = "Solo"
        mute.isHidden = !mutable; solo.isHidden = !soloable
        fader.onChange = { [weak controller] level in controller?.levelChanged(index, level) }
        meter.levels = stereo ? [0, 0] : [0]
        value.font = octaFont(10); value.alignment = .center
        for (row, routeTitle) in routes.enumerated() {
            let key = NSButton(title: routeTitle, target: controller, action: #selector(RytmMixerPanel.routeClicked(_:)))
            let cell = OctaKeyCell(); cell.fontSize = 10; cell.lightColor = rytmWhite
            applyOctaCell(key, cell); key.setButtonType(.pushOnPushOff)
            key.tag = row * 16 + index
            routeKeys.append(key)
        }
        channel.addItems(withTitles: ["OFF"] + (1...16).map { "\($0)" }); channel.font = .systemFont(ofSize: 9)
        channel.controlSize = .mini; channel.target = controller; channel.action = #selector(RytmMixerPanel.channelChanged(_:)); channel.tag = index
        channel.toolTip = "Rytm MIDI channel for this track. OFF disables remote control of the track."
        channel.isHidden = !showsChannel
        ([title, source, mute, solo, fader, meter, value, channel] + routeKeys).forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        let finish = RytmFinish.current
        NSGradient(starting: finish.raisedTop, ending: finish.raisedBottom)?.draw(in: body, angle: 90)
        finish.edgeHighlight.setStroke(); body.lineWidth = 1; body.stroke()
        finish.edgeShadow.setFill(); NSRect(x: 4, y: 34, width: bounds.width - 8, height: 1).fill()
    }
    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutStrip() }
    /// Top: header, Mute, Solo. Bottom: routing keys, MIDI channel, value. Fader and meter take everything in between.
    func layoutStrip() {
        let width = bounds.width, height = bounds.height, inset: CGFloat = 3
        title.frame = NSRect(x: 1, y: 4, width: width - 2, height: 18)
        source.frame = NSRect(x: 1, y: 20, width: width - 2, height: 13)
        var top: CGFloat = 38
        let keyHeight: CGFloat = 30
        // Wide strips (MAIN) put Mute and Solo side by side.
        if width >= 90 && !mute.isHidden && !solo.isHidden {
            let half = (width - 2 * inset) / 2
            mute.frame = NSRect(x: inset, y: top, width: half, height: keyHeight); solo.frame = NSRect(x: inset + half, y: top, width: half, height: keyHeight)
            top += keyHeight
        } else {
            for key in [mute, solo] where !key.isHidden { key.frame = NSRect(x: inset, y: top, width: width - 2 * inset, height: keyHeight); top += keyHeight }
        }
        var bottom = height - 4
        if showsChannel { channel.frame = NSRect(x: 2, y: bottom - 20, width: width - 4, height: 20); bottom -= 22 }
        for key in routeKeys.reversed() { key.frame = NSRect(x: inset, y: bottom - 26, width: width - 2 * inset, height: 26); bottom -= 26 }
        value.frame = NSRect(x: 1, y: bottom - 16, width: width - 2, height: 15); bottom -= 18
        let area = NSRect(x: 4, y: top + 6, width: width - 8, height: max(40, bottom - top - 8))
        let meterWidth: CGFloat = meter.levels.count > 1 ? 14 : 6
        meter.frame = NSRect(x: area.maxX - meterWidth, y: area.minY + RytmFader.capHeight / 2, width: meterWidth, height: area.height - RytmFader.capHeight)
        fader.frame = NSRect(x: area.minX, y: area.minY, width: area.width - meterWidth - 2, height: area.height)
    }
    /// Shows one strip's state; `midiChannel` 255 = OFF.
    func update(level: Int, muted: Bool, soloed: Bool, enabled: Bool, midiChannel: UInt8? = nil) {
        if let midiChannel { channel.selectItem(at: midiChannel == 255 ? 0 : Int(midiChannel) + 1) }
        fader.value = level; value.stringValue = "\(level)"
        fader.isEnabled = enabled; mute.isEnabled = enabled; solo.isEnabled = enabled
        mute.state = muted ? .on : .off; solo.state = soloed ? .on : .off
        title.textColor = enabled ? .labelColor : .tertiaryLabelColor
        value.textColor = enabled ? .labelColor : .tertiaryLabelColor
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
