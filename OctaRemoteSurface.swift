import Cocoa

/// Layout of the remote surface, measured from its top-left; it fills the REMOTE tab of the 720 pt Octatrack panel.
private enum RemoteMetrics {
    static let trackKey: CGFloat = 64, rowKey: CGFloat = 44, gap: CGFloat = 6
    static let screen = NSRect(x: 80, y: 44, width: 332, height: 176)
    static let knob = NSSize(width: 78, height: 96)
    static let knobTop: CGFloat = 300, sceneTop: CGFloat = 408, trigTop: CGFloat = 486, trigHeight: CGFloat = 52
}

/// "Octatrack Remote": the MKII's performance surface over stock MIDI — track select, five parameter pages with
/// LEVEL + six knobs, crossfader with scenes, 16 trig keys in TRACKS / pattern / bank / mute / scene modes.
/// Lives in the Octatrack panel's REMOTE tab, whose shared transport row under it plays and stops the unit;
/// built on first use, so its MIDI client opens only once the tab is shown.
final class OctaRemoteSurface: NSObject {
    /// Top of the unit-setup lines under the trig row (three lines of 15 pt pixel font).
    private static let setupTop = RemoteMetrics.trigTop + RemoteMetrics.trigHeight + 20
    static let height: CGFloat = setupTop + 66
    /// Section rules under the screen block, above the trig row and above the setup lines, as distances from the surface top.
    static let dividerTops: [CGFloat] = [290, 474, setupTop - 10]
    let view = OctaFlippedView()
    private let link = OctaRemoteLink()
    private var state = OctaRemoteState()
    private var channels = OctaRemoteChannels()
    /// Every track message on the auto channel: for projects whose TRIG CHANNELs are OFF (reaches only the unit's active track).
    private var autoOnly = monitorDefaults.bool(forKey: "octaRemoteAutoOnly") {
        didSet { monitorDefaults.set(autoOnly, forKey: "octaRemoteAutoOnly"); applyChannels() }
    }
    /// Value of scene 1 in CC 55/56. The firmware clamps 0…15 (octabam disassembly), so 0; kept a setting until checked on the unit.
    private var sceneOffset = monitorDefaults.integer(forKey: "octaRemoteSceneOffset") {
        didSet { monitorDefaults.set(sceneOffset, forKey: "octaRemoteSceneOffset") }
    }
    private var lastSent = ""
    private var log = OctaMIDILog()
    /// MON key: the screen lists the last messages in and out instead of the page values.
    private var showMonitor = false
    /// Uptimes of the last message in, out and clock tick, for the IN / OUT / CLK lamps.
    private var lastIn: TimeInterval = 0, lastOut: TimeInterval = 0, lastClock: TimeInterval = 0
    private var lampRefreshPending = false

    private let screen = OctaRemoteScreen()
    private let setupLabel = NSTextField(wrappingLabelWithString: "")
    private var cardKey: NSButton!, syncKey: NSButton!, autoKey: NSButton!, portKey: NSButton!, monitorKey: NSButton!
    private var trackKeys: [NSButton] = [], pageKeys: [NSButton] = [], modeKeys: [NSButton] = [], trigKeys: [NSButton] = []
    private var knobs: [OctaRemoteKnob] = []
    private let levelKnob = OctaRemoteKnob()
    private let fader = OctaRemoteFader()
    private var sceneKeys: [NSButton] = []

    override init() {
        super.init()
        let auto = monitorDefaults.integer(forKey: "octaRemoteAutoChannel")
        if (1...16).contains(auto) { channels.auto = auto; channels.program = auto }
        let programSend = monitorDefaults.integer(forKey: "octaRemoteProgramSendChannel")
        channels.programSend = (1...16).contains(programSend) ? programSend : nil
        buildViews()
        applyChannels()
        link.onMessage = { [weak self] message in self?.receive(message) }
        link.onSent = { [weak self] bytes in self?.logSent(bytes) }
        link.onClock = { [weak self] in self?.lastClock = ProcessInfo.processInfo.systemUptime; self?.flashLamps() }
        link.onConnection = { [weak self] _ in self?.refresh() }
        refresh()
    }

    // MARK: Building

    @discardableResult private func key(_ title: String, _ action: Selector, tag: Int, fontSize: CGFloat = 15) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.tag = tag
        let cell = OctaKeyCell(); cell.fontSize = fontSize
        applyOctaCell(button, cell)
        button.setButtonType(.momentaryPushIn)
        view.addSubview(button)
        return button
    }
    private func buildViews() {
        setupLabel.font = octaFont(15); setupLabel.textColor = .secondaryLabelColor
        view.addSubview(setupLabel)
        cardKey = key("CARD", #selector(cardClicked), tag: 0, fontSize: 10)
        view.addSubview(screen)
        for track in 0..<8 {
            let button = key("T\(track + 1)", #selector(trackClicked(_:)), tag: track)
            (button.cell as? OctaKeyCell)?.isTrackKey = true
            trackKeys.append(button)
        }
        pageKeys = OctaRemotePage.allCases.map { key($0.title, #selector(pageClicked(_:)), tag: $0.rawValue) }
        modeKeys = OctaRemoteTrigMode.allCases.map { key($0.title, #selector(modeClicked(_:)), tag: $0.rawValue, fontSize: 10) }
        syncKey = key("SYNC", #selector(requestClicked), tag: 0, fontSize: 10)
        autoKey = key("AUTO CH", #selector(autoClicked), tag: 0, fontSize: 10)
        portKey = key("PORT", #selector(portClicked), tag: 0, fontSize: 10)
        portKey.toolTip = "MIDI IN / OUT ports (AUTO = OctaBAM USB, or a DIN interface), Offline, PROG CH SEND channel, scene value"
        monitorKey = key("MON", #selector(monitorClicked), tag: 0, fontSize: 10)
        monitorKey.toolTip = "MIDI monitor on the screen: the last messages in and out (clock is shown by the CLK lamp)"
        levelKnob.caption = "LEVEL"
        levelKnob.onChange = { [weak self] value in self?.sendLevel(value) }
        view.addSubview(levelKnob)
        for index in 0..<6 {
            let knob = OctaRemoteKnob()
            knob.onChange = { [weak self] value in self?.sendKnob(index, value) }
            view.addSubview(knob); knobs.append(knob)
        }
        sceneKeys = ["A", "B"].enumerated().map { key($1, #selector(sceneKeyClicked(_:)), tag: $0, fontSize: 20) }
        fader.onChange = { [weak self] value in self?.sendGlobal(OctaRemoteCC.crossfader, value) }
        view.addSubview(fader)
        trigKeys = (0..<16).map { key("\($0 + 1)", #selector(trigClicked(_:)), tag: $0) }
    }
    /// Places every control for a surface `width` wide (top-down coordinates): T1–T4 | screen | T5–T8 with the page keys
    /// under the screen and the trig-mode / transport keys beside it, then LEVEL + six knobs in one row,
    /// the crossfader between scene keys A and B, and the 16 trig keys.
    func layout(width: CGFloat) {
        let m = RemoteMetrics.self
        view.setFrameSize(NSSize(width: width, height: Self.height))
        setupLabel.frame = NSRect(x: 0, y: Self.setupTop, width: width, height: Self.height - Self.setupTop)
        cardKey.frame = NSRect(x: width - 86, y: 0, width: 86, height: 36)
        screen.frame = m.screen
        for (track, button) in trackKeys.enumerated() {
            let x = track < 4 ? 0 : m.screen.maxX + 16
            button.frame = NSRect(x: x, y: m.screen.minY + CGFloat(track % 4) * m.rowKey, width: m.trackKey, height: m.rowKey)
        }
        for (index, button) in pageKeys.enumerated() {
            button.frame = NSRect(x: m.screen.minX + CGFloat(index) * 67, y: m.screen.maxY + 12, width: 64, height: m.rowKey)
        }
        // Right column: the six trig-mode keys in pairs, then SYNC / AUTO CH and PORT / MON.
        let column = m.screen.maxX + 16 + m.trackKey + 16, columnKey = (width - column - m.gap) / 2
        let columnKeys: [NSButton] = modeKeys + [syncKey, autoKey, portKey, monitorKey]
        for (index, button) in columnKeys.enumerated() {
            button.frame = NSRect(x: column + CGFloat(index % 2) * (columnKey + m.gap), y: m.screen.minY + CGFloat(index / 2) * (m.rowKey + m.gap),
                                  width: columnKey, height: m.rowKey)
        }
        let knobPitch = (width - m.knob.width) / 6
        for (index, knob) in ([levelKnob] + knobs).enumerated() {
            knob.frame = NSRect(x: CGFloat(index) * knobPitch, y: m.knobTop, width: m.knob.width, height: m.knob.height)
        }
        sceneKeys[0].frame = NSRect(x: 0, y: m.sceneTop, width: 70, height: 52)
        sceneKeys[1].frame = NSRect(x: width - 70, y: m.sceneTop, width: 70, height: 52)
        fader.frame = NSRect(x: 80, y: m.sceneTop + 2, width: width - 160, height: 48)
        let trigWidth = (width - 15 * m.gap) / 16
        for (trig, button) in trigKeys.enumerated() {
            button.frame = NSRect(x: CGFloat(trig) * (trigWidth + m.gap), y: m.trigTop, width: trigWidth, height: m.trigHeight)
        }
    }

    // MARK: Actions

    @objc private func trackClicked(_ sender: NSButton) {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { return toggleMute(sender.tag) }
        state.selectedTrack = sender.tag; refresh()
    }
    @objc private func pageClicked(_ sender: NSButton) {
        state.page = OctaRemotePage(rawValue: sender.tag)!; refresh()
    }
    @objc private func modeClicked(_ sender: NSButton) {
        state.trigMode = OctaRemoteTrigMode(rawValue: sender.tag)!; refresh()
    }
    @objc private func sceneKeyClicked(_ sender: NSButton) {
        state.trigMode = sender.tag == 0 ? .sceneA : .sceneB; refresh()
    }
    /// CC 61 value 0 on every channel in use: the unit answers with its audio CC values (needs AUDIO CC OUT = INT+EXT).
    @objc private func requestClicked() {
        let used = Set(channels.tracks.compactMap { $0 } + [channels.auto]).sorted()
        used.forEach { send(OctaRemoteMessage.cc(OctaRemoteCC.sendRequest, 0, channel: $0), describe: "SYNC REQUEST") }
    }
    @objc private func cardClicked() { showOctaCard() }
    @objc private func monitorClicked() { showMonitor.toggle(); refresh() }
    /// PORT menu: MIDI IN and OUT (AUTO = OctaBAM USB by name, or any port, e.g. a DIN interface), Offline,
    /// the unit's PROG CH SEND channel and the scene-1 value.
    @objc private func portClicked() {
        let menu = NSMenu(), choice = link.choice
        func item(_ title: String, checked: Bool, _ apply: @escaping (inout OctaMIDIPortChoice) -> Void) -> NSMenuItem {
            OctaRemoteMenuItem(title, checked: checked) { [weak self] in
                guard let self else { return }
                var next = self.link.choice; apply(&next); self.link.choice = next; self.refresh()
            }
        }
        for (title, endpoints, current, isInput) in [("MIDI IN (from the Octatrack)", OctaMIDIPorts.sources, choice.source, true),
                                                    ("MIDI OUT (to the Octatrack)", OctaMIDIPorts.destinations, choice.destination, false)] {
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: ""); header.isEnabled = false
            menu.addItem(header)
            menu.addItem(item("AUTO · OctaBAM USB", checked: current == nil) { isInput ? ($0.source = nil) : ($0.destination = nil) })
            for endpoint in endpoints {
                let id = OctaMIDIPorts.uniqueID(endpoint)
                menu.addItem(item(OctaMIDIPorts.label(endpoint), checked: current == id) { isInput ? ($0.source = id) : ($0.destination = id) })
            }
        }
        menu.addItem(.separator())
        menu.addItem(item("Offline · send nothing to the Octatrack", checked: choice.offline) { $0.offline.toggle() })
        menu.addItem(.separator())
        let program = NSMenuItem(title: "PROG CH SEND channel (pattern reports)", action: nil, keyEquivalent: ""), programMenu = NSMenu()
        for channel in [0] + Array(1...16) {
            programMenu.addItem(OctaRemoteMenuItem(channel == 0 ? "AUTO · lowest track channel (\(channels.programSendChannel))" : "\(channel)",
                                                   checked: (channels.programSend ?? 0) == channel) { [weak self] in
                monitorDefaults.set(channel, forKey: "octaRemoteProgramSendChannel")
                self?.channels.programSend = channel == 0 ? nil : channel; self?.refresh()
            })
        }
        program.submenu = programMenu; menu.addItem(program)
        let scene = NSMenuItem(title: "Scene 1 = CC 55/56 value", action: nil, keyEquivalent: ""), sceneMenu = NSMenu()
        for offset in [0, 1] {
            sceneMenu.addItem(OctaRemoteMenuItem("\(offset)", checked: sceneOffset == offset) { [weak self] in self?.sceneOffset = offset; self?.refresh() })
        }
        scene.submenu = sceneMenu; menu.addItem(scene)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: portKey.bounds.maxY), in: portKey)
    }
    @objc private func autoClicked() { autoOnly.toggle(); refresh() }
    @objc private func trigClicked(_ sender: NSButton) {
        let trig = sender.tag
        switch state.trigMode {
        case .tracks:
            let channel = channels.channel(for: state.selectedTrack), note = OctaRemoteMessage.tracksNote(trig: trig)
            send(OctaRemoteMessage.note(note, on: true, channel: channel), describe: "ch\(channel) NOTE \(note)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.link.send(OctaRemoteMessage.note(note, on: false, channel: channel))
            }
        case .pattern:
            state.pattern = trig; state.noteSent(.pattern)
            send(OctaRemoteMessage.pattern(bank: state.bank, pattern: trig, channel: channels.program),
                 describe: "PATTERN \(OctaRemoteMessage.patternName(bank: state.bank, pattern: trig))")
        case .bank:
            state.bank = trig; state.trigMode = .pattern
        case .mute:
            if trig < 8 { toggleMute(trig) }
        case .sceneA, .sceneB:
            let isA = state.trigMode == .sceneA
            if isA { state.sceneA = trig } else { state.sceneB = trig }
            state.noteSent(isA ? .sceneA : .sceneB)
            sendGlobal(isA ? OctaRemoteCC.sceneA : OctaRemoteCC.sceneB, trig + sceneOffset)
        }
        refresh()
    }

    // MARK: Sending

    private func send(_ bytes: [UInt8], describe: String) {
        lastSent = link.send(bytes) ? describe : link.choice.offline ? "OFFLINE · NOT SENT" : "NOT SENT · NO MIDI OUT PORT"
        refresh()
    }
    private func logSent(_ bytes: [UInt8]) {
        OctaRemoteParser.decode(bytes).forEach { log.add($0, outgoing: true) }
        lastOut = ProcessInfo.processInfo.systemUptime; flashLamps()
    }
    /// Redraws now and once more after the lamp hold time, so IN / OUT / CLK go dark again; one pending redraw at a time.
    private func flashLamps() {
        if showMonitor || !lampRefreshPending { refresh() }
        guard !lampRefreshPending else { return }
        lampRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + OctaRemoteScreen.lampHold + 0.05) { [weak self] in
            self?.lampRefreshPending = false; self?.refresh()
        }
    }
    private func sendKnob(_ index: Int, _ value: Int) {
        let track = state.selectedTrack, channel = channels.channel(for: track), cc = state.page.firstCC + UInt8(index)
        state.knobs[track][state.page.rawValue][index] = value
        state.noteSent(.knob(track: track, page: state.page.rawValue, knob: index))
        send(OctaRemoteMessage.cc(cc, value, channel: channel), describe: "ch\(channel) CC\(cc) = \(value)")
    }
    private func sendLevel(_ value: Int) {
        let channel = channels.channel(for: state.selectedTrack)
        state.levels[state.selectedTrack] = value
        state.noteSent(.level(track: state.selectedTrack))
        send(OctaRemoteMessage.cc(OctaRemoteCC.level, value, channel: channel), describe: "ch\(channel) LEVEL = \(value)")
    }
    /// Crossfader and scene slots are global; the unit takes them on the auto channel.
    private func sendGlobal(_ cc: UInt8, _ value: Int) {
        if cc == OctaRemoteCC.crossfader { state.crossfader = value; state.noteSent(.crossfader) }
        send(OctaRemoteMessage.cc(cc, value, channel: channels.auto), describe: "ch\(channels.auto) CC\(cc) = \(value)")
    }
    private func toggleMute(_ track: Int) {
        state.muted[track].toggle(); state.noteSent(.mute(track: track))
        let channel = channels.channel(for: track)
        send(OctaRemoteMessage.cc(OctaRemoteCC.mute, state.muted[track] ? 127 : 0, channel: channel),
             describe: "T\(track + 1) \(state.muted[track] ? "MUTED" : "UNMUTED")")
    }

    // MARK: Feedback and display

    private func receive(_ message: OctaRemoteIncoming) {
        log.add(message, outgoing: false)
        lastIn = ProcessInfo.processInfo.systemUptime; flashLamps()
        guard state.apply(message, channels: channels, sceneOffset: sceneOffset) else { return }
        if case let .control(channel, number, value) = message { lastSent = "IN ch\(channel) CC\(number) = \(value)" }
        if case let .program(_, number) = message { lastSent = "IN PROGRAM \(number)" }
        refresh()
    }
    private func applyChannels() {
        let stored = (monitorDefaults.array(forKey: "octaRemoteTrackChannels") as? [Int]).flatMap { $0.count == 8 ? $0 : nil }?
            .map { (1...16).contains($0) ? $0 : nil }
        channels.tracks = autoOnly ? Array(repeating: nil, count: 8) : stored ?? (1...8).map { $0 }
        setupLabel.stringValue = octaPixelText(autoOnly
            ? "AUTO CH \(channels.auto): every message reaches the unit's ACTIVE track only.\nFor per-track control set PROJECT > MIDI > CHANNELS T1–T8 = 1–8\nand turn AUTO CH off."
            : "CHANNELS: T1–T8 = 1–8, AUTO \(channels.auto)\nCONTROL: AUDIO CC IN on, AUDIO CC OUT INT+EXT\nSYNC: PROG CH SEND + RECEIVE on")
    }
    private func refresh() {
        let track = state.selectedTrack
        for (index, button) in trackKeys.enumerated() {
            let light: OctaChannelLight = index == track ? .audio : state.muted[index] ? .unassigned : .ready
            (button.cell as? OctaKeyCell)?.channelLight = light; button.needsDisplay = true
        }
        pageKeys.forEach { setOctaLit($0, $0.tag == state.page.rawValue) }
        modeKeys.forEach { setOctaLit($0, $0.tag == state.trigMode.rawValue) }
        sceneKeys.forEach { setOctaLit($0, ($0.tag == 0 && state.trigMode == .sceneA) || ($0.tag == 1 && state.trigMode == .sceneB)) }
        setOctaLit(autoKey, autoOnly)
        setOctaLit(monitorKey, showMonitor)
        setOctaLit(portKey, link.choice.offline || link.choice.source != nil || link.choice.destination != nil)
        for button in trigKeys {
            let trig = button.tag
            let lit: Bool
            switch state.trigMode {
            case .tracks: lit = false
            case .pattern: lit = trig == state.pattern
            case .bank: lit = trig == state.bank
            case .mute: lit = trig < 8 && state.muted[trig]
            case .sceneA: lit = trig == state.sceneA
            case .sceneB: lit = trig == state.sceneB
            }
            setOctaLit(button, lit)
            button.isEnabled = state.trigMode != .mute || trig < 8
        }
        let values = state.knobs[track][state.page.rawValue]
        // Dashed arc = the value the remote sent, not yet reported back by the unit (stock firmware never confirms it).
        for (index, knob) in knobs.enumerated() {
            knob.value = values[index]; knob.caption = state.page.knobLabels[index]
            knob.pending = values[index] != nil && !state.isConfirmed(.knob(track: track, page: state.page.rawValue, knob: index))
        }
        levelKnob.value = state.levels[track]
        levelKnob.pending = state.levels[track] != nil && !state.isConfirmed(.level(track: track))
        fader.value = state.crossfader
        let channel = channels.channel(for: track), now = ProcessInfo.processInfo.systemUptime
        let lamps = [now - lastIn, now - lastOut, now - lastClock].map { $0 < OctaRemoteScreen.lampHold }
        screen.content = .init(
            header: "T\(track + 1) · CH \(channel)\(channels.tracks[track] == nil ? " AUTO" : "") · \(OctaRemoteMessage.patternName(bank: state.bank, pattern: state.pattern)) · SCN \(state.sceneA + 1)/\(state.sceneB + 1)",
            page: state.page, values: values,
            footer: connectionText(),
            lamps: (lamps[0], lamps[1], lamps[2]),
            monitor: showMonitor ? log.entries.map { "\($0.outgoing ? "OUT" : "IN ") \($0.text)" } : nil)
    }
    /// Footer: last message while connected, otherwise which side is missing and why.
    private func connectionText() -> String {
        if link.choice.offline { return "OFFLINE · SENDING NOTHING" + (link.isListening ? " · IN " + link.inputLabel : "") }
        switch (link.isListening, link.isConnected) {
        case (true, true): return lastSent.isEmpty ? link.outputLabel : lastSent
        case (false, true): return "NO MIDI IN · OUT " + link.outputLabel
        case (true, false): return "NO MIDI OUT · IN " + link.inputLabel
        case (false, false):
            let picked = link.choice.source != nil || link.choice.destination != nil
            return picked ? "PICKED PORT ABSENT · PORT > AUTO FOR USB" : "OCTATRACK NOT CONNECTED"
        }
    }
}

/// Menu item that runs a closure; the PORT menu builds one per port and setting.
private final class OctaRemoteMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, checked: Bool, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { run() }
}
