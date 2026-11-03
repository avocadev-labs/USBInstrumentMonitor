import Cocoa

/// Lights or darkens a hardware key (`OctaKeyCell`, `DelugePadCell`); redraws only on change because transport state is polled every 50 ms.
func setOctaLit(_ key: NSButton, _ on: Bool) {
    guard let cell = key.cell as? HardwareLitCell, cell.lit != on else { return }
    cell.lit = on; key.needsDisplay = true
}

/// Shows ready / audio / MIDI on an Octatrack channel key; redraws only on change.
func setOctaChannelLight(_ key: NSButton, _ light: OctaChannelLight) {
    guard let cell = key.cell as? OctaKeyCell, cell.channelLight != light else { return }
    cell.channelLight = light; key.needsDisplay = true
}

/// Colours a row label (T1–T8, Main, Cue) in the pixel font; selected rows glow like a lit key, ready rows are a softer green.
func setOctaLabelLight(_ label: NSTextField, _ light: OctaChannelLight) {
    let colour = light == .ready ? light.capColor.withAlphaComponent(0.8) : light.capColor
    var attributes: [NSAttributedString.Key: Any] = [.font: label.font ?? octaFont(15), .foregroundColor: colour]
    if light.isSelected {
        let glow = NSShadow(); glow.shadowColor = colour.withAlphaComponent(0.8); glow.shadowBlurRadius = 5; glow.shadowOffset = .zero
        attributes[.shadow] = glow
    }
    label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: attributes)
}

/// What a key press over the Octatrack panel does.
enum OctaSpaceAction { case play, stop, swallow, pass }

/// Space toggles the Octatrack transport while the pointer is over its panel.
/// - Parameters:
///   - keyCode: hardware key code (49 = Space on every layout, Hebrew included).
///   - isRepeat: auto-repeat from a held key.
///   - hovering: the pointer is inside the visible Octatrack panel.
///   - typing: a text field (BPM) is being edited.
///   - playing: the machine's transport state as last seen or sent; nil = unknown.
/// - Returns: play or stop, swallow for a held Space, or pass to leave the key alone.
func octaSpaceAction(keyCode: UInt16, isRepeat: Bool, hovering: Bool, typing: Bool, playing: Bool?) -> OctaSpaceAction {
    guard keyCode == 49, hovering, !typing else { return .pass }
    if isRepeat { return .swallow }
    return playing == true ? .stop : .play
}

/// Hardware-style panels (Octatrack, Rytm): builds and places the keys. Routing, MIDI, clock and audio stay in `LaneControls`.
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
            let cell = OctaKeyCell(); cell.symbolName = symbol; cell.fontSize = 15; cell.lightColor = transportColours[index]
            applyOctaCell(control, cell)
        }
        transportPlay.title = "Play"; transportContinue.title = "Continue"; transportStop.title = "Stop"
        let cue = OctaKeyCell(); cue.fontSize = 15; cue.lightColor = light
        applyOctaCell(button, cue)
        for check in [clockToggle, startMachine] {
            let cell = OctaCheckCell(); cell.fillColor = light
            applyOctaCell(check, cell); check.setButtonType(.switch)
        }
        volume.trackFillColor = light
        applyOctaCell(tapTempoKey, OctaTapKeyCell())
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
    func adoptOctaLook(in view: NSView) {
        // The MKII lights PLAY green and STOP white; everything else keeps the Octatrack orange.
        adoptHardwareLook(in: view, light: octaOrange, transportLights: [ledPlayGreen, ledPlayGreen, ledStopWhite])
        octaSubtitle.font = octaFont(18); octaSubtitle.textColor = .secondaryLabelColor
        view.addSubview(octaSubtitle)
    }
    /// Space = Play / Stop through the existing transport while the pointer is over this panel (app active, no click needed).
    func installSpaceTransport() {
        spaceKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            let action = octaSpaceAction(keyCode: event.keyCode, isRepeat: event.isARepeat, hovering: self.isPointerOverPanel,
                                         typing: event.window?.firstResponder is NSText, playing: self.transport?.snapshot().0.playing)
            switch action {
            case .pass: return event
            case .swallow: return nil
            case .play, .stop: self.sendTransport(tag: action == .play ? 0 : 2); return nil
            }
        }
    }
    /// The pointer is inside this panel and the panel is on screen.
    var isPointerOverPanel: Bool {
        guard let view = container, let window = view.window, window.isVisible else { return false }
        return view.bounds.contains(view.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
    }
    /// A key that sends `action` to this panel.
    func octaKey(title: String, action: Selector, fontSize: CGFloat = 15, light: NSColor = octaOrange) -> NSButton {
        styleOctaKey(NSButton(title: title, target: self, action: action), fontSize: fontSize, light: light)
    }
    /// Gives a button (or a subclass such as `RytmHoldKey`) the hardware key cell.
    @discardableResult func styleOctaKey<Key: NSButton>(_ key: Key, fontSize: CGFloat = 15, light: NSColor = octaOrange) -> Key {
        let cell = OctaKeyCell(); cell.fontSize = fontSize; cell.lightColor = light
        applyOctaCell(key, cell)
        return key
    }
    /// Track 8 Normal/Master and Cue Normal/Studio as keys; the hidden segmented controls stay the source of truth.
    func buildOctaModeKeys(in view: NSView) {
        for (row, control) in [track8Mode, cueMode].enumerated() {
            for segment in 0..<control.segmentCount {
                let key = octaKey(title: control.label(forSegment: segment) ?? "", action: #selector(octaModeKeyClicked(_:)), fontSize: 10)
                key.tag = row * 2 + segment
                // Momentary, so a click never latches `state` on: only the segment selection lights a key (one per pair).
                key.setButtonType(.momentaryPushIn)
                view.addSubview(key); octaModeKeys.append(key)
            }
        }
        updateOctaModeKeys()
    }
    @objc func octaModeKeyClicked(_ sender: NSButton) {
        let control = sender.tag < 2 ? track8Mode : cueMode
        guard control.selectedSegment != sender.tag % 2 else { return }
        control.selectedSegment = sender.tag % 2
        octaConfigChanged()
    }
    func updateOctaModeKeys() {
        for key in octaModeKeys { setOctaLit(key, (key.tag < 2 ? track8Mode : cueMode).selectedSegment == key.tag % 2) }
    }
    /// One row label and three keys (pair, L, R) per Octatrack pair; a key's tag is its index in `choices`.
    func renderPairRows() {
        for pair in 0..<(choices.count / 3) {
            let parts = Array(choices[pair * 3..<pair * 3 + 3])
            let rowLabel = NSTextField(labelWithString: parts[0].name.components(separatedBy: " · ").first ?? "")
            rowLabel.font = octaFont(15); rowLabel.textColor = .secondaryLabelColor
            channelGrid.addSubview(rowLabel); pairLabels.append(rowLabel)
            for (offset, choice) in parts.enumerated() {
                let title = choice.mono ? "\(choice.index + 1)" : "\(choice.index * 2 + 1)–\(choice.index * 2 + 2)"
                let key = octaKey(title: title, action: #selector(octaKeyClicked(_:)))
                key.tag = pair * 3 + offset
                key.toolTip = (choice.mono ? "\(choice.name) as mono." : "\(choice.name) as a stereo pair.")
                    + " Click again to turn it off. Shift-click to add it to or remove it from the selection."
                channelGrid.addSubview(key); octaKeys.append(key)
            }
        }
    }
    /// Every key toggles: an unlit key becomes the only selection, a lit key turns off (alone it leaves silence);
    /// Shift-click adds or removes a mono channel, or both channels of a pair, from the current selection.
    @objc func octaKeyClicked(_ sender: NSButton) {
        guard choices.indices.contains(sender.tag) else { return }
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return toggleMono(choice: sender.tag) }
        let single = octaMonoChannels == nil && choices.indices.contains(selectedPair) ? choices[selectedPair] : nil
        guard let channels = octaClickToggling(choices[sender.tag], single: single, channels: octaMonoChannels) else { return select(choice: sender.tag) }
        setOctaChannels(channels)
    }
    /// The Octatrack's own MIDI Tracks 1–8 as a separate key row; a key's tag is its zero-based track.
    func buildOctaMIDIKeys(in view: NSView) {
        octaMIDILabel.font = octaFont(15); octaMIDILabel.textColor = .secondaryLabelColor
        octaMIDILabel.stringValue = octaPixelText("MIDI tracks")
        view.addSubview(octaMIDILabel)
        for track in 0..<8 {
            let key = octaKey(title: "M\(track + 1)", action: #selector(octaMIDIKeyClicked(_:)))
            key.tag = track
            key.toolTip = "Octatrack MIDI Track \(track + 1). Click to select or deselect (yellow). Independent of audio channels."
            view.addSubview(key); octaMIDIKeys.append(key)
        }
        updateOctaMIDIKeys()
    }
    /// Toggles one MIDI track; the audio selection and routing are untouched.
    @objc func octaMIDIKeyClicked(_ sender: NSButton) {
        let track = sender.tag
        if octaMIDITracks.contains(track) { octaMIDITracks.remove(track) } else { octaMIDITracks.insert(track) }
        updateOctaMIDIKeys()
        updateOctaPairLabels()
        status.stringValue = "MIDI Track \(track + 1) \(octaMIDITracks.contains(track) ? "selected" : "deselected")"
    }
    /// Square T1–T8 keys modelled on the machine's track keys. A click is the track's stereo-pair key click
    /// (toggle, Shift-click multi-select), so routing behaviour stays in `octaKeyClicked`.
    func buildOctaTrackKeys(in view: NSView) {
        for track in 0..<8 {
            let key = octaKey(title: "T\(track + 1)", action: #selector(octaKeyClicked(_:)))
            (key.cell as? OctaKeyCell)?.isTrackKey = true
            key.tag = track * 3
            key.toolTip = "Track \(track + 1): red = audio playing, yellow = MIDI Track \(track + 1) selected, green = ready, grey = unassigned. Click = the \(track * 2 + 1)–\(track * 2 + 2) pair key."
            view.addSubview(key); octaTrackKeys.append(key)
        }
        updateOctaPairLabels()
    }
    func updateOctaMIDIKeys() {
        for key in octaMIDIKeys { setOctaChannelLight(key, .midiKey(selected: octaMIDITracks.contains(key.tag), connected: octaMIDIConnected)) }
    }
    /// AUDIO / MIDI / SAMPLER / REMOTE page keys in the header; the routing grid, the MIDI track row, the sampler and the remote
    /// share the space under it.
    func buildOctaTabs(in view: NSView) {
        for (tag, title) in ["AUDIO", "MIDI", "SAMPLER", "REMOTE"].enumerated() {
            let key = octaKey(title: title, action: #selector(octaTabClicked(_:)))
            key.tag = tag
            key.setButtonType(.momentaryPushIn)
            key.toolTip = octaTabTips[tag]
            view.addSubview(key); octaTabKeys.append(key)
        }
        octaRightChannelLabel.alignment = .right
        view.addSubview(octaRightChannelLabel)
    }
    var octaTabTips: [String] {
        ["Audio routing: track, pair and mono channel keys", "MIDI tracks M1–M8",
         "Sample browser, slicing, slice chain and WAV + .ot export to the card",
         "Octatrack Remote: knobs, mutes, scenes, patterns and trigs over MIDI"]
    }
    /// OctaBAM USB audio is connected: the AUDIO tab and its routing keys work. MIDI, SAMPLER and REMOTE never depend on it.
    var octaAudioAvailable: Bool { selectedDevice != nil }
    /// The page on screen: a saved AUDIO page shows MIDI while OctaBAM is missing and comes back by itself on reconnect.
    var octaVisiblePage: Int { octaPage == 0 && !octaAudioAvailable ? 1 : octaPage }
    @objc func octaTabClicked(_ sender: NSButton) {
        guard octaVisiblePage != sender.tag, sender.tag != 0 || octaAudioAvailable else { return }
        octaPage = sender.tag
        // The sampler and remote pages are taller than the routing grid, so the panel is laid out again, not only shown.
        layoutOcta()
    }
    /// The sampler workspace, built on first use and fed the panel's own MIDI / USB audio detection and clock tempo.
    func octaSamplerWorkspace(in view: NSView) -> OctaSamplerWorkspace {
        if let existing = octaSampler { return existing }
        let workspace = OctaSamplerWorkspace()
        workspace.machineStatus = { [weak self] in (self?.octaMIDIConnected ?? false, self?.selectedDevice != nil) }
        workspace.tempo = { [weak self] in self?.transport?.clockBPM ?? 120 }
        view.addSubview(workspace.view)
        octaSampler = workspace
        return workspace
    }
    /// The remote surface, built on first use so its CoreMIDI client opens only once REMOTE is shown.
    func octaRemoteSurface(in view: NSView) -> OctaRemoteSurface {
        if let existing = octaRemote { return existing }
        let surface = OctaRemoteSurface()
        view.addSubview(surface.view)
        octaRemote = surface
        return surface
    }
    /// Shows the selected page's controls and lights its tab; routing state is untouched either way.
    func showOctaPage() {
        let page = octaVisiblePage
        let audio: [NSView] = [channelGrid, channelLabel, octaRightChannelLabel, track8Label, cueLabel] + octaTrackKeys + octaModeKeys
        let midi: [NSView] = [octaMIDILabel] + octaMIDIKeys
        audio.forEach { $0.isHidden = page != 0 }
        midi.forEach { $0.isHidden = page != 1 }
        octaSampler?.view.isHidden = page != 2
        octaSampler?.setActive(page == 2)
        octaRemote?.view.isHidden = page != 3
        for key in octaTabKeys { setOctaLit(key, key.tag == page) }
        octaSubtitle.stringValue = ["AUDIO ROUTING", "MIDI TRACKS", "SAMPLER", "REMOTE"][min(max(page, 0), 3)]
        showOctaAudioAvailability()
    }
    /// Enables or dims the AUDIO tab and every routing key from the OctaBAM check; the keys are rebuilt on each reload,
    /// so this runs after every layout. Saved routing is only read here, never written.
    func showOctaAudioAvailability() {
        let available = octaAudioAvailable
        if let audioTab = octaTabKeys.first(where: { $0.tag == 0 }) {
            audioTab.isEnabled = available
            audioTab.toolTip = available ? octaTabTips[0] : "OctaBAM USB Audio Required"
        }
        (octaKeys + octaTrackKeys + octaModeKeys).forEach { $0.isEnabled = available }
    }
    /// Places every control: header (title, AUDIO / MIDI), the mirrored routing grid or the MIDI page,
    /// then the shared machine controls. The grid grows with the pair count; the MIDI page reuses the same height.
    func layoutOcta() {
        let m = OctaMetrics.self
        let pairs = octaKeys.count / 3
        let gridHeight = octaGridHeight(pairs: pairs)
        let gridTop: CGFloat = 104, pageTop: CGFloat = 76
        let page = octaVisiblePage
        let pageHeights: [Int: CGFloat] = [2: OctaSamplerWorkspace.height, 3: OctaRemoteSurface.height]
        let below = pageHeights[page].map { pageTop + $0 + 8 } ?? gridTop + gridHeight + 12
        let height = below + machineControlsHeight, right = m.width - m.margin, gridWidth = right - m.margin
        func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ boxHeight: CGFloat) -> NSRect { panelRect(x, top, width, boxHeight, panelHeight: height) }
        // Two-line title so the AUDIO / MIDI tabs can sit in the true centre of the 720 pt panel.
        let titleWidth = layoutPanelTitle("OCTATRACK MKII", panelHeight: height, fontSize: 15)
        titleLabel.frame = box(m.margin, 16, titleWidth + 4, 22)
        octaSubtitle.frame = box(m.margin, 38, 220, 24)
        for (index, key) in octaTabKeys.enumerated() {
            key.frame = box(m.width / 2 - CGFloat(octaTabKeys.count) * 43 + 2 + CGFloat(index) * 86, 14, 82, 40)
        }
        if page == 2, let view = container {
            let sampler = octaSamplerWorkspace(in: view)
            sampler.layout(width: gridWidth)
            sampler.view.frame = box(m.margin, pageTop, gridWidth, OctaSamplerWorkspace.height)
        }
        if page == 3, let view = container {
            let remote = octaRemoteSurface(in: view)
            remote.layout(width: gridWidth)
            remote.view.frame = box(m.margin, pageTop, gridWidth, OctaRemoteSurface.height)
        }
        // Each half's header names its own column order: pair L R on the left, L R pair on the mirrored right.
        let headerWidth = m.sideWidth - m.trackColumnWidth - m.trackColumnGap
        for (label, text) in [(channelLabel, "CHANNELS · PAIR / L / R"), (octaRightChannelLabel, "CHANNELS · L / R / PAIR")] {
            label.stringValue = octaPixelText(text); label.font = octaFont(10); label.textColor = .secondaryLabelColor
        }
        channelLabel.frame = box(m.margin + m.trackColumnWidth + m.trackColumnGap, gridTop - 24, headerWidth, 16)
        octaRightChannelLabel.frame = box(right - m.sideWidth, gridTop - 24, headerWidth, 16)
        channelGrid.frame = box(m.margin, gridTop, gridWidth, gridHeight)
        let grid = octaGridLayout(pairs: pairs, width: gridWidth, height: gridHeight)
        let origin = channelGrid.frame.origin
        zip(octaKeys, grid.keys).forEach { $0.frame = $1 }
        for (pair, label) in pairLabels.enumerated() {
            label.frame = grid.labels[pair]; label.isHidden = pair < octaTrackKeys.count
        }
        zip(octaTrackKeys, grid.labels).forEach { $0.frame = $1.offsetBy(dx: origin.x, dy: origin.y) }
        zip(octaModeKeys, grid.modeKeys).forEach { $0.frame = $1.offsetBy(dx: origin.x, dy: origin.y) }
        for (label, frame) in zip([track8Label, cueLabel], grid.modeCaptions) {
            label.stringValue = label === track8Label ? "T8 MODE" : "CUE MODE"
            label.font = octaFont(10); label.textColor = .secondaryLabelColor; label.alignment = .center
            label.frame = frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        octaMIDILabel.frame = box(m.margin, gridTop - 28, 300, 20)
        let midiRow = box(m.margin, gridTop + 8, gridWidth, OctaMetrics.keyHeight)
        zip(octaMIDIKeys, octaMIDIKeyFrames(width: midiRow.width)).forEach { $0.frame = $1.offsetBy(dx: midiRow.minX, dy: midiRow.minY) }
        let dividers = layoutMachineControls(below: below, panelHeight: height)
        let divider = grid.divider.offsetBy(dx: origin.x, dy: origin.y)
        let remoteDividers = page == 3 ? OctaRemoteSurface.dividerTops.map { box(m.margin, pageTop + $0, gridWidth, 1) } : []
        octaBackground.dividers = dividers + [box(m.margin, 66, gridWidth, 1)] + (page == 0 ? [divider] : []) + remoteDividers
        showOctaPage()
    }
    /// The panel title in the pixel font at the top left.
    /// - Returns: the title's width, so a subtitle can follow it.
    @discardableResult func layoutPanelTitle(_ text: String, panelHeight: CGFloat, fontSize: CGFloat = 25) -> CGFloat {
        titleLabel.stringValue = text; titleLabel.font = octaFont(fontSize)
        let width = ceil(titleLabel.intrinsicContentSize.width)
        titleLabel.frame = panelRect(OctaMetrics.margin, 14, width + 4, 32, panelHeight: panelHeight)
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
        let m = OctaMetrics.self
        let right = m.width - m.margin
        func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ boxHeight: CGFloat) -> NSRect { panelRect(x, top, width, boxHeight, panelHeight: height) }
        octaBackground.frame = NSRect(x: 0, y: 0, width: m.width, height: height)
        clockToggle.frame = box(m.margin, below + 26, 130, 28)
        bpmField.font = octaFont(15); bpmLabel.font = octaFont(10)
        bpmField.frame = box(160, below + 26, 56, 26)
        bpmStepper.frame = box(216, below + 25, 19, 28)
        bpmLabel.frame = box(242, below + 30, 40, 18)
        tapTempoKey.frame = box(292, below + 12, 60, 60)
        transportStatus.font = octaFont(10); transportStatus.textColor = .secondaryLabelColor
        transportStatus.frame = box(m.margin, below + 62, 262, 34)
        for (index, key) in [transportPlay, transportContinue, transportStop].enumerated() {
            key.frame = box(right - 312 + CGFloat(index) * 108, below + 20, 96, 72)
        }
        volumeLabel.font = octaFont(15)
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
                (item as? NSTextField)?.font = octaFont(10)
                (item as? NSTextField).map { $0.stringValue = octaPixelText($0.stringValue) }
                item.frame = box(right - 290, below + 170, 290, 18)
            }
        }
        status.font = octaFont(10); status.textColor = .secondaryLabelColor
        status.frame = box(m.margin, below + 166, 380, 32)
        let size = NSSize(width: m.width, height: height)
        container?.setFrameSize(size); sizeChanged?(size)
        return [box(m.margin, below + 8, right - m.margin, 1), box(m.margin, below + 104, right - m.margin, 1)]
    }
}
