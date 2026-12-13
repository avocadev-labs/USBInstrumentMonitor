import Cocoa

/// Number field that also changes by vertical mouse drag (up = more), like a hardware encoder; a click without a drag
/// still starts text editing. Shift drags in tenths.
final class DragNumberField: NSTextField {
    /// Called with the new value while dragging; the owner clamps, applies and redraws it.
    var onDrag: ((Double) -> Void)?
    private static let pixelsPerStep: CGFloat = 3
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func mouseDown(with event: NSEvent) {
        guard let window, let onDrag else { return super.mouseDown(with: event) }
        var base = doubleValue, anchor = event.locationInWindow.y, fine = event.modifierFlags.contains(.shift)
        var dragged = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let nowFine = next.modifierFlags.contains(.shift)
            // Rebase when Shift changes so the new step size applies only to movement from here on, without a jump.
            if nowFine != fine { base = doubleValue; anchor = next.locationInWindow.y; fine = nowFine }
            let steps = ((next.locationInWindow.y - anchor) / Self.pixelsPerStep).rounded(.towardZero)
            guard dragged || steps != 0 else { continue }
            dragged = true
            onDrag(((base + Double(steps) * (fine ? 0.1 : 1)) * 10).rounded() / 10)
        }
        // The loop consumed the mouse-up, so super's tracking would wait for one: start the edit directly instead.
        if !dragged, window.makeFirstResponder(self) { currentEditor()?.selectAll(nil) }
    }
}

/// Hardware-style panels (Octatrack, Rytm, Deluge): the shared key look, title and clock/transport/footer block.
/// Routing, MIDI, clock and audio stay in `LaneControls`.
extension LaneControls {
    /// Runs first in `init`, so the types, states and targets configured afterwards land in the hardware cells.
    /// - Parameters:
    ///   - view: the popover content view.
    ///   - light: illumination of lit keys, ticked boxes and the volume fill.
    ///   - transportLights: LED colours of Play, Continue, Stop when the machine's transport keys differ from `light`.
    func adoptHardwareLook(in view: NSView, light: NSColor, transportLights: [NSColor]? = nil) {
        view.addSubview(octaBackground, positioned: .below, relativeTo: nil)
        let transportColours = transportLights ?? [light, light, light]
        for (index, (control, symbol)) in zip([transportPlay, transportContinue, transportStop], ["play", "forward", "stop"]).enumerated() {
            styleHardwareKey(control, family: .transport, light: transportColours[index])
            (control.cell as? HardwareKeyCell)?.symbolName = symbol
        }
        transportPlay.title = "Play"; transportContinue.title = "Continue"; transportStop.title = "Stop"
        styleHardwareKey(button, family: .navigation, light: light)
        for check in [clockToggle, startMachine] {
            let cell = PanelCheckCell(); cell.fillColor = light
            applyOctaCell(check, cell); check.setButtonType(.switch)
        }
        volume.trackFillColor = light
        applyOctaCell(tapTempoKey, HardwareTapKeyCell())
        tapTempoKey.target = self; tapTempoKey.action = #selector(tapTempoPressed)
        tapTempoKey.toolTip = "Tap the beat: sets the clock BPM from your last taps."
        view.addSubview(tapTempoKey)
    }
    /// Each tap after the first sets the clock tempo to the average of the recent taps.
    @objc func tapTempoPressed() {
        let result = tapTempo(taps: tapTimes, now: ProcessInfo.processInfo.systemUptime)
        tapTimes = result.taps
        guard let bpm = result.bpm else { status.stringValue = "Tap Tempo: keep tapping"; return }
        applyTempo(bpm)
        status.stringValue = "Tap Tempo: \(bpmField.stringValue) BPM"
    }
    /// A key of `family` that sends `action` to this panel (HardwareKeys.swift).
    func panelKey(title: String, action: Selector, family: HardwareKeyFamily, light: NSColor, fontSize: CGFloat? = nil) -> NSButton {
        hardwareKey(title, family: family, light: light, target: self, action: action, fontSize: fontSize)
    }
    /// The panel title in the pixel font at the top left.
    /// - Returns: the title's width, so a subtitle can follow it.
    @discardableResult func layoutPanelTitle(_ text: String, panelHeight: CGFloat, fontSize: CGFloat = 25) -> CGFloat {
        titleLabel.stringValue = text; titleLabel.font = panelFont(fontSize)
        let width = ceil(titleLabel.intrinsicContentSize.width)
        titleLabel.frame = panelRect(PanelMetrics.margin, 14, width + 4, 32, panelHeight: panelHeight)
        return width
    }
    /// Height of the clock, transport and footer block under a panel's main area.
    var machineControlsHeight: CGFloat { 210 }
    /// Clock row, transport keys, volume / CUE / Auto CUE / Refresh / Quit and the status lines, shared by the hardware panels;
    /// also sizes the background and the popover.
    /// - Parameters:
    ///   - below: distance from the panel top to the end of the machine-specific area.
    ///   - panelHeight: full panel height (`below + machineControlsHeight`).
    /// - Returns: the two horizontal section dividers.
    func layoutMachineControls(below: CGFloat, panelHeight height: CGFloat) -> [NSRect] {
        let m = PanelMetrics.self
        let right = m.width - m.margin
        func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ boxHeight: CGFloat) -> NSRect { panelRect(x, top, width, boxHeight, panelHeight: height) }
        octaBackground.frame = NSRect(x: 0, y: 0, width: m.width, height: height)
        clockToggle.frame = box(m.margin, below + 26, 130, 28)
        bpmField.font = panelFont(15); bpmLabel.font = panelFont(10)
        bpmField.frame = box(160, below + 26, 56, 26)
        bpmStepper.frame = box(216, below + 25, 19, 28)
        bpmLabel.frame = box(242, below + 30, 40, 18)
        tapTempoKey.frame = box(292, below + 12, 60, 60)
        transportStatus.font = panelFont(10); transportStatus.textColor = .secondaryLabelColor
        transportStatus.frame = box(m.margin, below + 62, 262, 34)
        for (index, key) in [transportPlay, transportContinue, transportStop].enumerated() {
            key.frame = box(right - 312 + CGFloat(index) * 108, below + 20, 96, 72)
        }
        volumeLabel.font = panelFont(15)
        volumeLabel.frame = box(m.margin, below + 125, 64, 20)
        volume.frame = box(92, below + 122, 132, 26)
        playbackMark.frame = box(232, below + 123, 28, 22)
        button.frame = box(268, below + 118, 80, 36)
        startMachine.frame = box(358, below + 122, 124, 28)
        for (index, item) in hardwareFooter.enumerated() {
            switch index {
            case 0, 1: item.frame = box(486 + CGFloat(index) * 110, below + 118, 100, 36)
            default:
                (item as? NSTextField)?.alignment = .right; (item as? NSTextField)?.textColor = .secondaryLabelColor
                (item as? NSTextField)?.font = panelFont(10)
                (item as? NSTextField).map { $0.stringValue = panelPixelText($0.stringValue) }
                item.frame = box(right - 290, below + 170, 290, 18)
            }
        }
        status.font = panelFont(10); status.textColor = .secondaryLabelColor
        status.frame = box(m.margin, below + 166, 380, 32)
        let size = NSSize(width: m.width, height: height)
        container?.setFrameSize(size); sizeChanged?(size)
        return [box(m.margin, below + 8, right - m.margin, 1), box(m.margin, below + 104, right - m.margin, 1)]
    }
}
