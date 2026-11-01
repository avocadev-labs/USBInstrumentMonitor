import Cocoa

/// Layout of the remote window, measured from the top-left.
private enum RemoteMetrics {
    static let width: CGFloat = 1000, height: CGFloat = 600, margin: CGFloat = 24
    static let trackKey: CGFloat = 64
    static let screen = NSRect(x: 104, y: 70, width: 332, height: 176)
    static let knob = NSSize(width: 78, height: 96)
    static let trigTop: CGFloat = 512, trigHeight: CGFloat = 60
}

/// "Octatrack Remote": the MKII's performance surface over stock MIDI — track select, five parameter pages with
/// LEVEL + six knobs, crossfader with scenes, 16 trig keys in TRACKS / pattern / bank / mute / scene modes, transport.
final class OctaRemoteWindowController: NSWindowController {
    private let link = OctaRemoteLink()
    private var state = OctaRemoteState()
    private var channels = OctaRemoteChannels()
    /// Every track message on the auto channel: for projects whose TRIG CHANNELs are OFF (reaches only the unit's active track).
    private var autoOnly = monitorDefaults.bool(forKey: "octaRemoteAutoOnly") {
        didSet { monitorDefaults.set(autoOnly, forKey: "octaRemoteAutoOnly"); applyChannels() }
    }
    /// Value of scene 1 in CC 55/56; the community reports both 0 and 1, so it is a setting until checked on the unit.
    private let sceneOffset = monitorDefaults.integer(forKey: "octaRemoteSceneOffset")
    private var lastSent = ""

    private let panel = OctaPanelView()
    private let screen = OctaRemoteScreen()
    private let titleLabel = NSTextField(labelWithString: "Octatrack Remote")
    private let setupLabel = NSTextField(wrappingLabelWithString: "")
    private var trackKeys: [NSButton] = [], pageKeys: [NSButton] = [], modeKeys: [NSButton] = [], trigKeys: [NSButton] = []
    private var knobs: [OctaRemoteKnob] = []
    private let levelKnob = OctaRemoteKnob()
    private let fader = OctaRemoteFader()
    private var sceneKeys: [NSButton] = []
    private var autoKey: NSButton!

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: RemoteMetrics.width, height: RemoteMetrics.height),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Octatrack Remote"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("OctaRemoteWindow")
        super.init(window: window)
        let auto = monitorDefaults.integer(forKey: "octaRemoteAutoChannel")
        if (1...16).contains(auto) { channels.auto = auto; channels.program = auto }
        buildViews()
        applyChannels()
        link.onMessage = { [weak self] message in self?.receive(message) }
        link.onConnection = { [weak self] _ in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    // MARK: Building

    @discardableResult private func key(_ title: String, _ action: Selector, tag: Int, fontSize: CGFloat = 15) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.tag = tag
        let cell = OctaKeyCell(); cell.fontSize = fontSize
        applyOctaCell(button, cell)
        button.setButtonType(.momentaryPushIn)
        panel.addSubview(button)
        return button
    }
    private func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        panelRect(x, top, width, height, panelHeight: RemoteMetrics.height)
    }
    private func buildViews() {
        let m = RemoteMetrics.self
        panel.frame = NSRect(x: 0, y: 0, width: m.width, height: m.height)
        window?.contentView = panel
        titleLabel.font = octaFont(25); titleLabel.textColor = .labelColor
        titleLabel.frame = box(m.margin, 14, 320, 32); panel.addSubview(titleLabel)
        setupLabel.font = octaFont(10); setupLabel.textColor = .secondaryLabelColor
        setupLabel.frame = box(360, 12, m.width - 360 - m.margin - 100, 44); panel.addSubview(setupLabel)
        key("CARD", #selector(cardClicked), tag: 0, fontSize: 10).frame = box(m.width - m.margin - 86, 10, 86, 44)
        screen.frame = box(m.screen.minX, m.screen.minY, m.screen.width, m.screen.height); panel.addSubview(screen)
        for track in 0..<8 {
            let button = key("T\(track + 1)", #selector(trackClicked(_:)), tag: track)
            (button.cell as? OctaKeyCell)?.isTrackKey = true
            let x = track < 4 ? m.margin : m.screen.maxX + 16, top = m.screen.minY + CGFloat(track % 4) * 46 - 6
            button.frame = box(x, top, m.trackKey, 46)
            trackKeys.append(button)
        }
        for page in OctaRemotePage.allCases {
            let button = key(page.title, #selector(pageClicked(_:)), tag: page.rawValue)
            button.frame = box(m.screen.minX + CGFloat(page.rawValue) * 67, m.screen.maxY + 12, 64, 44)
            pageKeys.append(button)
        }
        layoutKnobs()
        for mode in OctaRemoteTrigMode.allCases {
            let button = key(mode.title, #selector(modeClicked(_:)), tag: mode.rawValue, fontSize: 10)
            button.frame = box(m.margin + CGFloat(mode.rawValue) * 74, 336, 70, 44)
            modeKeys.append(button)
        }
        let play = key("PLAY", #selector(transportClicked(_:)), tag: 0xFA, fontSize: 10)
        (play.cell as? OctaKeyCell)?.symbolName = "play"
        play.frame = box(m.margin, 400, 70, 64)
        let stop = key("STOP", #selector(transportClicked(_:)), tag: 0xFC, fontSize: 10)
        (stop.cell as? OctaKeyCell)?.symbolName = "stop"
        stop.frame = box(m.margin + 74, 400, 70, 64)
        key("SYNC", #selector(requestClicked), tag: 0, fontSize: 10).frame = box(m.margin + 74 * 2, 410, 70, 44)
        autoKey = key("AUTO CH", #selector(autoClicked), tag: 0, fontSize: 10)
        autoKey.frame = box(m.margin + 74 * 3, 410, 70, 44)
        for trig in 0..<16 {
            let width = (m.width - 2 * m.margin - 15 * 6) / 16
            let button = key("\(trig + 1)", #selector(trigClicked(_:)), tag: trig)
            button.frame = box(m.margin + CGFloat(trig) * (width + 6), m.trigTop, width, m.trigHeight)
            trigKeys.append(button)
        }
        panel.dividers = [box(m.margin, 62, m.width - 2 * m.margin, 1), box(m.margin, m.trigTop - 18, m.width - 2 * m.margin, 1),
                          box(500, 74, 1, 400)]
    }
    /// LEVEL + A B C on the top row, D E F under A B C, crossfader with scene keys below, as on the MKII.
    private func layoutKnobs() {
        let m = RemoteMetrics.self, left: CGFloat = 540, pitch: CGFloat = 104
        levelKnob.caption = "LEVEL"
        levelKnob.frame = box(left, 74, m.knob.width, m.knob.height)
        levelKnob.onChange = { [weak self] value in self?.sendLevel(value) }
        panel.addSubview(levelKnob)
        for index in 0..<6 {
            let knob = OctaRemoteKnob()
            knob.frame = box(left + pitch * CGFloat(1 + index % 3), 74 + CGFloat(index / 3) * 112, m.knob.width, m.knob.height)
            knob.onChange = { [weak self] value in self?.sendKnob(index, value) }
            panel.addSubview(knob); knobs.append(knob)
        }
        for (index, title) in ["A", "B"].enumerated() {
            let button = key(title, #selector(sceneKeyClicked(_:)), tag: index, fontSize: 20)
            button.frame = box(index == 0 ? left : m.width - m.margin - 70, 330, 70, 60)
            sceneKeys.append(button)
        }
        fader.frame = box(left + 80, 336, m.width - m.margin - 70 - left - 90, 48)
        fader.onChange = { [weak self] value in self?.sendGlobal(OctaRemoteCC.crossfader, value) }
        panel.addSubview(fader)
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
    @objc private func transportClicked(_ sender: NSButton) {
        send([UInt8(sender.tag)], describe: sender.tag == 0xFA ? "START" : "STOP")
    }
    /// CC 61 value 0 on every channel in use: the unit answers with its audio CC values (needs AUDIO CC OUT = INT+EXT).
    @objc private func requestClicked() {
        let used = Set(channels.tracks.compactMap { $0 } + [channels.auto]).sorted()
        used.forEach { send(OctaRemoteMessage.cc(OctaRemoteCC.sendRequest, 0, channel: $0), describe: "SYNC REQUEST") }
    }
    @objc private func cardClicked() { showOctaCard() }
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
            state.pattern = trig
            send(OctaRemoteMessage.pattern(bank: state.bank, pattern: trig, channel: channels.program),
                 describe: "PATTERN \(OctaRemoteMessage.patternName(bank: state.bank, pattern: trig))")
        case .bank:
            state.bank = trig; state.trigMode = .pattern
        case .mute:
            if trig < 8 { toggleMute(trig) }
        case .sceneA, .sceneB:
            let isA = state.trigMode == .sceneA
            if isA { state.sceneA = trig } else { state.sceneB = trig }
            sendGlobal(isA ? OctaRemoteCC.sceneA : OctaRemoteCC.sceneB, trig + sceneOffset)
        }
        refresh()
    }

    // MARK: Sending

    private func send(_ bytes: [UInt8], describe: String) {
        lastSent = link.send(bytes) ? describe : "NOT SENT · OCTATRACK NOT CONNECTED"
        refresh()
    }
    private func sendKnob(_ index: Int, _ value: Int) {
        let track = state.selectedTrack, channel = channels.channel(for: track), cc = state.page.firstCC + UInt8(index)
        state.knobs[track][state.page.rawValue][index] = value
        send(OctaRemoteMessage.cc(cc, value, channel: channel), describe: "ch\(channel) CC\(cc) = \(value)")
    }
    private func sendLevel(_ value: Int) {
        let channel = channels.channel(for: state.selectedTrack)
        state.levels[state.selectedTrack] = value
        send(OctaRemoteMessage.cc(OctaRemoteCC.level, value, channel: channel), describe: "ch\(channel) LEVEL = \(value)")
    }
    /// Crossfader and scene slots are global; the unit takes them on the auto channel.
    private func sendGlobal(_ cc: UInt8, _ value: Int) {
        if cc == OctaRemoteCC.crossfader { state.crossfader = value }
        send(OctaRemoteMessage.cc(cc, value, channel: channels.auto), describe: "ch\(channels.auto) CC\(cc) = \(value)")
    }
    private func toggleMute(_ track: Int) {
        state.muted[track].toggle()
        let channel = channels.channel(for: track)
        send(OctaRemoteMessage.cc(OctaRemoteCC.mute, state.muted[track] ? 127 : 0, channel: channel),
             describe: "T\(track + 1) \(state.muted[track] ? "MUTED" : "UNMUTED")")
    }

    // MARK: Feedback and display

    private func receive(_ message: OctaRemoteIncoming) {
        guard state.apply(message, channels: channels) else { return }
        if case let .control(channel, number, value) = message { lastSent = "IN ch\(channel) CC\(number) = \(value)" }
        if case let .program(_, number) = message { lastSent = "IN PROGRAM \(number)" }
        refresh()
    }
    private func applyChannels() {
        let stored = (monitorDefaults.array(forKey: "octaRemoteTrackChannels") as? [Int]).flatMap { $0.count == 8 ? $0 : nil }?
            .map { (1...16).contains($0) ? $0 : nil }
        channels.tracks = autoOnly ? Array(repeating: nil, count: 8) : stored ?? (1...8).map { $0 }
        setupLabel.stringValue = octaPixelText(autoOnly
            ? "AUTO CH \(channels.auto): every message reaches the unit's ACTIVE track only. Set PROJECT > MIDI > CHANNELS T1–T8 = 1–8 and turn AUTO CH off for per-track control."
            : "Unit setup: CHANNELS T1–T8 = 1–8, AUTO \(channels.auto) · CONTROL: AUDIO CC IN on, CC OUT INT+EXT · SYNC: PROG CH RECEIVE on.")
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
        for (index, knob) in knobs.enumerated() {
            knob.value = values[index]; knob.caption = state.page.knobLabels[index]
        }
        levelKnob.value = state.levels[track]
        fader.value = state.crossfader
        let channel = channels.channel(for: track)
        screen.content = .init(
            header: "T\(track + 1) · CH \(channel)\(channels.tracks[track] == nil ? " AUTO" : "") · \(OctaRemoteMessage.patternName(bank: state.bank, pattern: state.pattern)) · SCN \(state.sceneA + 1)/\(state.sceneB + 1)",
            page: state.page, values: values,
            footer: link.isConnected ? (lastSent.isEmpty ? "CONNECTED" : lastSent) : "OCTATRACK NOT CONNECTED")
    }
}

private var octaRemoteController: OctaRemoteWindowController?

/// Shows the Octatrack Remote window, creating it (and its MIDI client) on first use.
func showOctaRemote() {
    let controller = octaRemoteController ?? OctaRemoteWindowController()
    octaRemoteController = controller
    controller.showWindow(nil)
    controller.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
}
