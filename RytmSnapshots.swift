import Cocoa

/// Stand-in host for offscreen renders: no audio lane, 12-channel stems, nothing to reload.
private final class RytmSnapshotHost: RytmMixerHost {
    var lane: AudioLane? { nil }
    var channelCount: Int { 12 }
    func reload() {}
}

/// `--render-rytm <folder>`: draws the header (title, GREY | BLACK, view keys), MIXER (both modes, panel and window sizes),
/// SAMPLER pages and PADS states to PNGs for layout review, once per finish (`grey-…`, `black-…`). Nothing is activated,
/// so no MIDI, clock or audio is opened; the meters show a fixed test pattern, labelled as such.
func rytmRenderSnapshots(to folder: URL) {
    _ = NSApplication.shared
    NSApp.appearance = NSAppearance(named: .darkAqua)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let chosen = monitorDefaults.object(forKey: RytmFinish.defaultsKey)
    defer { monitorDefaults.set(chosen, forKey: RytmFinish.defaultsKey) }
    for finish in RytmFinish.allCases {
        RytmFinish.current = finish
        rytmRenderFinish(finish, to: folder)
    }
}

private func rytmRenderFinish(_ finish: RytmFinish, to folder: URL) {
    let host = RytmSnapshotHost(), link = RytmMixerLink()
    func render(_ content: NSView, size: NSSize, name: String) {
        let background = OctaPanelView(frame: NSRect(origin: .zero, size: size))
        background.paint(finish)
        background.appearance = finish.appearance
        content.frame = background.bounds.insetBy(dx: 0, dy: 10); background.addSubview(content)
        let window = NSWindow(contentRect: background.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = finish.appearance; window.contentView = background
        let name = finish.title.lowercased() + "-" + name
        background.layoutSubtreeIfNeeded()
        guard let bitmap = background.bitmapImageRepForCachingDisplay(in: background.bounds) else { return }
        background.cacheDisplay(in: background.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        content.removeFromSuperview()
        print("rendered \(name).png \(Int(size.width))×\(Int(size.height))")
    }
    // Header as laid out by `layoutRytm`: title, GREY | BLACK under it, the view keys on the right.
    let header = NSView(frame: NSRect(x: 0, y: 0, width: OctaMetrics.width, height: 52))
    let title = NSTextField(labelWithString: "Analog Rytm MKII"); title.font = octaFont(25)
    title.frame = NSRect(x: OctaMetrics.margin, y: 52 - 14 - 32 + 10, width: ceil(title.intrinsicContentSize.width) + 4, height: 32)
    let finishSwitch = RytmFinishSwitch(frame: NSRect(x: OctaMetrics.margin + 2, y: 52 - 41 - 18 + 10, width: RytmFinishSwitch.size.width,
                                                      height: RytmFinishSwitch.size.height))
    finishSwitch.finish = finish
    header.addSubview(title); header.addSubview(finishSwitch)
    // Keyboard capture indicator (RytmKeyboardHost.swift), lit = capture on.
    let keyboardKey = NSButton(title: "KBD", target: nil, action: nil)
    let keyboardCell = OctaKeyCell(); keyboardCell.fontSize = 9; keyboardCell.lightColor = rytmWhite
    applyOctaCell(keyboardKey, keyboardCell); setOctaLit(keyboardKey, true)
    keyboardKey.frame = NSRect(x: OctaMetrics.margin + 2 + RytmFinishSwitch.size.width + 8, y: 52 - 41 - 18 + 10, width: 56, height: RytmFinishSwitch.size.height)
    header.addSubview(keyboardKey)
    let helpKey = NSButton(title: "?", target: nil, action: nil)
    let helpCell = OctaKeyCell(); helpCell.fontSize = 11; helpCell.lightColor = rytmWhite
    applyOctaCell(helpKey, helpCell)
    helpKey.frame = NSRect(x: keyboardKey.frame.maxX + 6, y: keyboardKey.frame.minY, width: 26, height: RytmFinishSwitch.size.height)
    header.addSubview(helpKey)
    // Same key width as `layoutRytm`: the views share the row right of the title.
    let keyCount = CGFloat(RytmView.allCases.count), right = OctaMetrics.width - OctaMetrics.margin
    let keyWidth = min(120, (right - OctaMetrics.margin - ceil(title.intrinsicContentSize.width) - 16) / keyCount - 6)
    for (index, view) in RytmView.allCases.enumerated() {
        let key = NSButton(title: view.title, target: nil, action: nil)
        let cell = OctaKeyCell(); cell.fontSize = 15; cell.lightColor = rytmWhite
        applyOctaCell(key, cell); setOctaLit(key, view == .pads)
        key.frame = NSRect(x: right - keyCount * (keyWidth + 6) + 6 + CGFloat(index) * (keyWidth + 6), y: 52 - 14 - 40 + 10, width: keyWidth, height: 40)
        header.addSubview(key)
    }
    render(header, size: NSSize(width: OctaMetrics.width, height: 72), name: "header")
    // SDCR with a sample status (no Pi needed) and offline.
    let sidecar = SidecarPanel(link: SidecarLink(defaults: monitorDefaults))
    render(sidecar.view, size: NSSize(width: OctaMetrics.width, height: SidecarMetrics.height + 20), name: "sidecar-offline")
    sidecar.refresh(sidecarSampleStatus, .ok)
    render(sidecar.view, size: NSSize(width: OctaMetrics.width, height: SidecarMetrics.height + 20), name: "sidecar")
    // The ⌘K / ? GUIDE tab, from the default letters layout, at the width it gets inside the reference's scroll view.
    let guide = RytmKeyGuideView(frame: .zero)
    guide.reload(bindings: RytmKeyboardLayoutManager.defaults(padLayout: .standard), query: "", width: OctaMetrics.width - 46)
    let guideFrame = NSView(frame: NSRect(x: 0, y: 0, width: OctaMetrics.width, height: guide.frame.height + 20))
    guide.frame.origin = NSPoint(x: 14, y: 10); guideFrame.addSubview(guide)
    render(guideFrame, size: NSSize(width: OctaMetrics.width, height: guideFrame.frame.height + 20), name: "keyboard-guide")
    // REC · PLAY · STOP in each state, lit by the same `rytmTransportLights` the panel uses (blinking states at their lit instant).
    let transportRow = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 68))
    let transportKeys = [("Rec", "circle.fill", ledRecRed, "record"), ("Play", "play", ledPlayGreen, "play"), ("Stop", "stop", ledStopWhite, "stop")].enumerated().map { index, spec in
        let key = NSButton(title: spec.0, target: nil, action: nil)
        let cell = OctaKeyCell(); cell.symbolName = spec.1; cell.fontSize = 15; cell.lightColor = spec.2
        cell.art = RytmButtonArt.named(spec.3, legend: true)
        applyOctaCell(key, cell); key.frame = NSRect(x: 10 + CGFloat(index) * 108, y: 0, width: 96, height: 68)
        transportRow.addSubview(key); return key
    }
    let transportStates: [(String, RytmTransportPhase, RytmRecordMode)] = [
        ("stopped", .stopped, .off), ("playing", .playing, .off), ("grid", .stopped, .grid),
        ("live", .playing, .live(quantized: false)), ("step", .stopped, .step), ("paused", .paused, .off),
    ]
    for (name, phase, record) in transportStates {
        let lights = rytmTransportLights(phase: phase, record: record, time: 0)
        zip(transportKeys, [lights.record, lights.play, lights.stop]).forEach { setOctaLit($0, $1) }
        render(transportRow, size: NSSize(width: 340, height: 88), name: "transport-\(name)")
    }
    // A held key: the pressed sprite under the same LED (PLAY held while playing).
    zip(transportKeys, [false, true, false]).forEach { setOctaLit($0, $1) }
    transportKeys[1].cell?.isHighlighted = true
    render(transportRow, size: NSSize(width: 340, height: 88), name: "transport-play-held")
    transportKeys[1].cell?.isHighlighted = false
    // Encoders turned to minimum, centre and maximum (TUN, bipolar), and one whose value is not read yet.
    let knobRow = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 90))
    let tune = RytmParam("TUN", cc: 24, nrpn: 8, offset: 0x2C, range: 40...88, format: .bipolar, name: "Tune")
    for (index, value) in [40, 64, 88, nil].enumerated() {
        let knob = RytmKnob(frame: NSRect(x: CGFloat(index) * 80, y: 0, width: 80, height: 90))
        knob.param = tune; knob.value = value; knob.source = value == nil ? .unknown : .confirmed
        knobRow.addSubview(knob)
    }
    render(knobRow, size: NSSize(width: 320, height: 110), name: "encoders")
    let mixer = RytmMixerPanel(owner: host, link: link)
    for (machine, label) in [(false, "computer"), (true, "machine")] {
        mixer.mode.selectedSegment = machine ? 1 : 0
        mixer.rebuild()
        // Test pattern only (no audio in a render): a falling ramp across the strips.
        for (index, strip) in mixer.strips.enumerated() { strip.meter.levels = strip.meter.levels.map { _ in max(0, 0.95 - Double(index) * 0.09) } }
        render(mixer.view, size: NSSize(width: OctaMetrics.width, height: RytmMixerMetrics.height + 20), name: "mixer-\(label)-panel")
        render(mixer.view, size: NSSize(width: 1180, height: 640), name: "mixer-\(label)-window")
    }
    mixer.mode.selectedSegment = 0; mixer.rebuild()
    render(mixer.view, size: RytmMixerMetrics.minimumWindowSize, name: "mixer-computer-minimum")
    let sampler = RytmSamplerWorkspace(mixer: link)
    let smplSize = NSSize(width: OctaMetrics.width, height: RytmSamplerMetrics.height + 20)
    for page in RytmSamplerPage.allCases where ![.trig, .fx, .library].contains(page) {
        sampler.showPage(page); render(sampler.view, size: smplSize, name: "smpl-\(page.title.lowercased())")
    }
    sampler.showPage(.library); render(sampler.view, size: smplSize, name: "smpl-library-slots")
    sampler.showPage(.library, drive: true); render(sampler.view, size: smplSize, name: "smpl-library-drive")
    for (block, fx) in rytmFXPages.enumerated() { sampler.showPage(.fx, block: block); render(sampler.view, size: smplSize, name: "smpl-fx-\(fx.title.lowercased())") }
    for (block, name) in ["trig", "euclid", "retrig"].enumerated() { sampler.showPage(.trig, block: block); render(sampler.view, size: smplSize, name: "smpl-trig-" + name) }
    let openSections = RytmSectionStore.expanded
    sampler.showPage(.sections); sampler.setAllSectionsExpanded(true)
    render(sampler.view, size: smplSize, name: "smpl-sections-all-open")
    sampler.setAllSectionsExpanded(false); render(sampler.view, size: smplSize, name: "smpl-sections-all-closed")
    RytmSectionStore.expanded = openSections
    // PADS LEDs in every mode state, from the same `rytmPadLED` the panel uses (MUTE: tracks 2, 7, 11 muted).
    let grid = NSView(frame: NSRect(x: 0, y: 0, width: 4 * RytmMetrics.pitchX, height: RytmMetrics.gridHeight))
    let pads = (0..<12).map { RytmPad(track: $0, name: rytmPadName($0)) }
    let gridSize = NSSize(width: grid.frame.width + 40, height: grid.frame.height + 40)
    zip(pads, rytmPadLayout()).forEach { pad, frame in pad.frame = frame; pad.setPowered(true); grid.addSubview(pad) }
    let states: [(String, RytmPadMode, Bool, Int?, Double?)] = [
        ("play", .play, false, nil, nil), ("mute", .mute, false, nil, nil), ("chro", .chromatic, false, nil, nil), ("scne", .scene, false, nil, nil),
        ("scne-edit", .scene, true, nil, nil), ("perf-held", .performance, false, 5, nil), ("perf-pressure", .performance, false, nil, 0.5),
        ("perf-edit", .performance, true, nil, nil),
    ]
    for (name, mode, editing, held, pressure) in states {
        for pad in pads {
            if mode == .mute { pad.show(muted: [2, 7, 11].contains(pad.track), monitored: pad.track == 0); continue }
            if mode == .play { pad.show(led: rytmPlayLED(pad: pad.track, selected: 1), ring: false); continue }
            let led = rytmPadLED(mode: mode, editing: editing, pad: pad.track, activeScene: 3, held: held, pressure: pad.track == 9 ? pressure : nil)
            pad.show(led: led, ring: pad.track == 4)
        }
        render(grid, size: gridSize, name: "pads-" + name)
    }
    // Held pads: the pressed sprite under the LED (MUTE state; BD lit and held, LT muted and held).
    for pad in pads { pad.show(muted: [2, 5, 7, 11].contains(pad.track), monitored: false) }
    [pads[0], pads[5]].forEach { $0.showPressed(true) }
    render(grid, size: gridSize, name: "pads-pressed")
    [pads[0], pads[5]].forEach { $0.showPressed(false) }
    // CHRO windows straddling octaves: each pad takes its own note's colour and name.
    for (name, base) in [("chro-low", 18), ("chro-high", 42)] {
        for pad in pads {
            pad.show(led: rytmChromaticLED(note: base + pad.track), ring: false)
            pad.showLabel(RytmChromatic.name(base + pad.track))
        }
        render(grid, size: gridSize, name: "pads-" + name)
    }
}
