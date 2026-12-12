import Cocoa

// SYNTH page. Outgoing control and incoming feedback are kept apart:
// - Out: notes and CCs on MIDI Follow channel A, Start / Stop for PLAY.
// - In: Follow feedback CCs, the Deluge's own screen (DelugeScreenMirror), its MIDIFollow.XML (DelugeFollowConfigReader)
//   and received Start / Stop.
// A knob shows a solid arc only for a value the Deluge sent back; a value only this Mac sent is dashed.
// What the installed firmware can't do remotely (load presets, select a clip, press SONG / CLIP / AFFECT ENTIRE) is shown
// disabled, with the reason, instead of being imitated.

/// The page's knobs, taken from the Follow table (DelugeFollowParams.swift) with the page's shorter captions.
enum DelugeSynthParams {
    private static func knob(_ fileName: String, _ caption: String? = nil) -> DelugeSynthParam {
        let param = DelugeFollowParams.named(fileName)
        return DelugeSynthParam(caption: caption ?? param.caption, fileName: param.fileName, defaultCC: param.defaultCC, group: param.group)
    }
    static let level = knob("volumePostFX")
    static let pan = knob("pan")
    static let cutoff = knob("lpfFrequency")
    static let resonance = knob("lpfResonance")
    static let fm1 = knob("modulator1Volume")
    static let fm2 = knob("modulator2Volume")
    static let attack = knob("env1Attack", "ATTACK")
    static let release = knob("env1Release", "RELEASE")
    static let delayTime = knob("delayRate")

    /// The selectable knob pairs, top knob first.
    static let pairs: [(top: DelugeSynthParam, bottom: DelugeSynthParam?)] = [
        (level, pan), (cutoff, fm1), (resonance, fm2), (attack, release), (delayTime, nil),
    ]
    static let pairKey = "delugeSynthPair"
    /// This many feedback CCs within `burstWindow` = the Deluge re-sent its mapped values (clip or preset changed).
    static let burstCount = 4
    static let burstWindow: TimeInterval = 0.08
}

/// A knob's value as far as this Mac knows: what it sent and what the Deluge reported.
struct DelugeParamValue: Equatable {
    var sent: Int?
    var confirmed: Int?
    /// The value to draw.
    var shown: Int? { sent ?? confirmed }
    /// Sent and not (yet) reported back with the same value.
    var pending: Bool { sent != nil && sent != confirmed }
}

/// Values per CC on the target channel.
struct DelugeParamValues {
    private(set) var byCC: [UInt8: DelugeParamValue] = [:]
    subscript(cc: UInt8) -> DelugeParamValue { byCC[cc] ?? DelugeParamValue() }
    mutating func sent(_ cc: UInt8, _ value: Int) { byCC[cc, default: DelugeParamValue()].sent = value }
    /// A report from the Deluge replaces whatever was sent.
    mutating func reported(_ cc: UInt8, _ value: Int) { byCC[cc] = DelugeParamValue(sent: nil, confirmed: value) }
    /// The Deluge's context changed: values it did not re-send no longer describe the clip.
    mutating func keepOnly(_ ccs: Set<UInt8>) { byCC = byCC.filter { ccs.contains($0.key) && $0.value.confirmed != nil } }
    mutating func forgetAll() { byCC = [:] }
}

/// Groups feedback CCs that arrive together, to notice the burst the Deluge sends on a clip / preset change.
struct DelugeFeedbackBurst {
    private(set) var ccs: Set<UInt8> = []
    private var last: TimeInterval = -.infinity
    private var count = 0
    /// - Returns: the CCs of the current group once it is large enough to be a burst (every later CC of it too), else nil.
    mutating func add(_ cc: UInt8, at time: TimeInterval) -> Set<UInt8>? {
        if time - last > DelugeSynthParams.burstWindow { ccs = []; count = 0 }
        last = time; count += 1; ccs.insert(cc)
        return count >= DelugeSynthParams.burstCount ? ccs : nil
    }
}

/// The SYNTH page of the Deluge panel.
final class DelugeSynthPage: NSView {
    static let height: CGFloat = 486
    let link: DelugeFollowLink
    let mirror: DelugeScreenMirror
    let settings: DelugeFollowConfigReader
    /// Sends Start (true) or Stop (false); set by the panel, which owns the transport.
    var onTransport: ((Bool) -> Void)?
    /// Opens the Deluge Params window; set by the panel.
    var onParams: (() -> Void)?
    /// Opens the Deluge Preset window; set by the panel.
    var onPreset: (() -> Void)?
    private(set) var values = DelugeParamValues()
    private var burst = DelugeFeedbackBurst()
    private var lastFeedback: Date?
    private var lastContextChange: Date?
    /// Track the Deluge last fed back on (track feedback), with when.
    private var selectedTrack: (track: Int, at: Date)?
    private var machinePlaying: Bool?
    private var playSentOnly = false

    private let screenTitle = NSTextField(labelWithString: "")
    private let screen = DelugeScreenView()
    private let previous = NSButton(title: "‹  PREV", target: nil, action: nil)
    private let next = NSButton(title: "NEXT  ›", target: nil, action: nil)
    private let presetNote = NSTextField(wrappingLabelWithString: "")
    private let targetTitle = NSTextField(labelWithString: "")
    private let songKey = NSButton(title: "SONG", target: nil, action: nil)
    private let clipKey = NSButton(title: "CLIP", target: nil, action: nil)
    private let affectKey = NSButton(title: "AFFECT ENTIRE", target: nil, action: nil)
    private let targetText = NSTextField(wrappingLabelWithString: "")
    private let readSettings = NSButton(title: "READ SETTINGS", target: nil, action: nil)
    private let paramsKey = NSButton(title: "PARAMS", target: nil, action: nil)
    private let presetKey = NSButton(title: "PRESET", target: nil, action: nil)
    private let play = NSButton(title: "PLAY", target: nil, action: nil)
    private let playNote = NSTextField(wrappingLabelWithString: "")
    private let topKnob = OctaRemoteKnob()
    private let bottomKnob = OctaRemoteKnob()
    private let topValue = NSTextField(labelWithString: "")
    private let bottomValue = NSTextField(labelWithString: "")
    private let emptyBottom = NSTextField(labelWithString: "—")
    private var pairKeys: [NSButton] = []
    private let keyboard: DelugeKeyboard
    private let legend = NSTextField(wrappingLabelWithString: "")
    private var refresh: Timer?
    override var isFlipped: Bool { true }

    private var pairIndex: Int {
        get { min(max(0, monitorDefaults.integer(forKey: DelugeSynthParams.pairKey)), DelugeSynthParams.pairs.count - 1) }
        set { monitorDefaults.set(newValue, forKey: DelugeSynthParams.pairKey) }
    }
    private var pair: (top: DelugeSynthParam, bottom: DelugeSynthParam?) { DelugeSynthParams.pairs[pairIndex] }

    init(link: DelugeFollowLink) {
        self.link = link
        mirror = DelugeScreenMirror(send: { [weak link] in link?.sendSysEx($0) ?? false })
        settings = DelugeFollowConfigReader(send: { [weak link] in link?.sendSysEx($0) ?? false })
        keyboard = DelugeKeyboard(link: link)
        super.init(frame: .zero)
        for (label, text) in [(screenTitle, "DELUGE SCREEN"), (targetTitle, "TARGET")] {
            label.attributedStringValue = NSAttributedString(string: text, attributes: [
                .font: delugeFont(10, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent(0.6), .kern: 1.4])
        }
        for label in [presetNote, targetText, playNote, legend] {
            label.font = delugeFont(10, weight: .regular); label.textColor = delugeCream.withAlphaComponent(0.6)
        }
        screen.toolTip = "The Deluge's own OLED, mirrored over USB MIDI (HID display sysex). In a synth clip it shows the loaded preset."
        presetNote.stringValue = "Change presets on the Deluge (SELECT). No remote load on this firmware."
        for key in [previous, next] {
            applyDelugePad(key, fontSize: 10); key.isEnabled = false
            key.toolTip = "Not available on this firmware: Program Change, MIDI Follow and the stock sysex can't change a preset."
        }
        for key in [songKey, clipKey, affectKey] {
            applyDelugePad(key, fontSize: 9); key.isEnabled = false
            key.toolTip = "Press this on the Deluge. The installed firmware has no MIDI or sysex command for it, and doesn't report its state."
        }
        applyDelugePad(readSettings, fontSize: 9)
        readSettings.target = self; readSettings.action = #selector(readSettingsClicked)
        readSettings.toolTip = "Read the Deluge's MIDI Follow settings from its card (\(DelugeFollowFile.path))"
        applyDelugePad(paramsKey, fontSize: 9).lightColor = delugeRed
        paramsKey.target = self; paramsKey.action = #selector(paramsClicked)
        paramsKey.toolTip = "All 81 MIDI Follow parameters, by group, and ENABLE MIDI FOLLOW"
        applyDelugePad(presetKey, fontSize: 9).lightColor = delugeRed
        presetKey.target = self; presetKey.action = #selector(presetClicked)
        presetKey.toolTip = "Edit a whole synth preset (oscillator / filter / LFO / FX types, envelopes) and save a copy to the card"
        let playCell = applyDelugePad(play, fontSize: 18, symbol: "play.fill")
        playCell.lightColor = delugeSignal
        play.target = self; play.action = #selector(playClicked)
        play.toolTip = "MIDI Start / Stop to the Deluge. Lit only when the Deluge itself reports that it is playing."
        for knob in [topKnob, bottomKnob] {
            knob.accent = delugeLED; knob.captionFont = delugeFont(9, weight: .semibold)
        }
        topKnob.onChange = { [weak self] in self?.turned(top: true, $0) }
        bottomKnob.onChange = { [weak self] in self?.turned(top: false, $0) }
        for label in [topValue, bottomValue, emptyBottom] {
            label.font = delugeFont(9, weight: .semibold); label.textColor = delugeCream.withAlphaComponent(0.7); label.alignment = .center
        }
        pairKeys = DelugeSynthParams.pairs.enumerated().map { index, pair in
            let key = NSButton(title: "\(index + 1)  " + [pair.top.caption, pair.bottom?.caption].compactMap { $0 }.joined(separator: " / "),
                               target: self, action: #selector(pairClicked(_:)))
            applyDelugePad(key, fontSize: 9).lightColor = delugeRed
            key.tag = index
            return key
        }
        legend.stringValue = "Knob arcs: solid = value the Deluge sent back · dashed = sent from this Mac, not confirmed · none = unknown."
        ([screenTitle, screen, previous, next, presetNote, targetTitle, songKey, clipKey, affectKey, targetText, readSettings, paramsKey, presetKey,
          play, playNote, topKnob, bottomKnob, topValue, bottomValue, emptyBottom, keyboard, legend] + pairKeys).forEach(addSubview)

        mirror.wanted = { [weak self] in self?.isOnScreen ?? false }
        mirror.changed = { [weak self] in self?.showScreen() }
        settings.changed = { [weak self] in self?.settingsChanged() }
        // Once a second: ages (stale screen, selected track) and the settings read once the page is first seen.
        refresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        showPair(); showTarget(); showTransport(playing: nil, sent: false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    deinit { refresh?.invalidate() }

    private var isOnScreen: Bool { window?.isVisible == true && !isHiddenOrHasHiddenAncestor }

    // MARK: outgoing

    @objc private func readSettingsClicked() { settings.reload() }
    @objc private func paramsClicked() { paramsKey.state = .off; onParams?() }
    @objc private func presetClicked() { presetKey.state = .off; onPreset?() }
    @objc private func playClicked() {
        play.state = .off // only showTransport lights it
        onTransport?(machinePlaying != true)
    }
    @objc private func pairClicked(_ sender: NSButton) {
        sender.state = .off
        pairIndex = sender.tag
        showPair()
    }
    private func turned(top: Bool, _ value: Int) {
        guard let param = top ? pair.top : pair.bottom else { return }
        let cc = param.cc(in: settings.config)
        guard cc <= 127 else { return showPair() }
        link.cc(cc, value: value)
        values.sent(cc, value)
        showPair()
    }

    // MARK: incoming

    /// A CC from the Deluge on any channel.
    func received(channel: Int, cc: UInt8, value: Int) {
        let now = Date()
        if let track = settings.config?.trackByChannel[channel], channel != link.channel {
            selectedTrack = (track, now)
        }
        guard channel == link.channel else { return showTarget() }
        lastFeedback = now
        if let group = burst.add(cc, at: ProcessInfo.processInfo.systemUptime) {
            lastContextChange = now
            values.keepOnly(group)
        }
        values.reported(cc, value)
        showPair(); showTarget()
    }
    /// The Deluge disconnected or the target channel changed: nothing known about the clip any more.
    func forgetValues() {
        values.forgetAll(); lastFeedback = nil; lastContextChange = nil; selectedTrack = nil
        showPair(); showTarget()
    }
    func linkStateChanged() { showTarget() }
    func connectionChanged(_ connected: Bool) {
        forgetValues()
        if connected, isOnScreen { settings.reload() }
        if !connected { showTransport(playing: nil, sent: false) }
    }
    /// - Parameters:
    ///   - playing: the transport state (nil = unknown).
    ///   - sent: the state comes from this Mac's last Start / Stop, not from the Deluge.
    func showTransport(playing: Bool?, sent: Bool) {
        machinePlaying = playing; playSentOnly = sent
        setOctaLit(play, playing == true && !sent)
        play.title = playing == true && sent ? "PLAY · SENT" : "PLAY"
        playNote.stringValue = switch (playing, sent) {
        case (true, false): "Playing: reported by the Deluge."
        case (false, false): "Stopped: reported by the Deluge."
        case (_?, true): "Start / Stop sent; the Deluge hasn't reported its state (needs MIDI CLOCK OUT on)."
        case (nil, _): "Transport state unknown. Needs MIDI CLOCK IN on the Deluge to obey, CLOCK OUT to report."
        }
    }

    private func settingsChanged() {
        if let channel = settings.config?.channelA, channel != link.channel {
            // The Deluge's setting is the truth: send where it listens.
            link.channel = channel
            forgetValues()
        }
        showPair(); showTarget()
    }
    private func tick() {
        if isOnScreen, settings.state == .idle, link.connected { settings.reload() }
        showScreen(); showTarget()
    }

    // MARK: display

    private func showScreen() {
        screen.frame128 = mirror.frame
        screen.live = mirror.isLive
        screen.placeholder = link.connected ? "NO SCREEN REPLY" : "DELUGE NOT CONNECTED"
    }
    private func showPair() {
        for key in pairKeys { setOctaLit(key, key.tag == pairIndex) }
        show(pair.top, on: topKnob, label: topValue)
        if let bottom = pair.bottom { show(bottom, on: bottomKnob, label: bottomValue) }
        bottomKnob.isHidden = pair.bottom == nil; bottomValue.isHidden = pair.bottom == nil; emptyBottom.isHidden = pair.bottom != nil
    }
    private func show(_ param: DelugeSynthParam, on knob: OctaRemoteKnob, label: NSTextField) {
        let cc = param.cc(in: settings.config)
        knob.caption = param.caption
        guard cc <= 127 else {
            knob.value = nil; knob.pending = false; knob.toolTip = "\(param.caption) is not mapped in the Deluge's MIDIFollow.XML."
            label.stringValue = "NOT MAPPED"; label.textColor = delugeAmber
            return
        }
        let value = values[cc]
        knob.value = value.shown; knob.pending = value.pending
        knob.toolTip = "\(param.caption) · CC \(cc) on MIDI Follow channel A (ch \(link.channel)). Drag or scroll, ⇧ fine, ⌥-click centre."
            + (param == DelugeSynthParams.fm1 || param == DelugeSynthParams.fm2 ? " Audible only when the synth is in FM mode." : "")
        label.textColor = value.pending ? delugeCream.withAlphaComponent(0.5) : delugeCream.withAlphaComponent(0.85)
        label.stringValue = switch (value.sent, value.confirmed) {
        case (nil, let confirmed?): "DELUGE \(confirmed)"
        case (let sent?, let confirmed?) where sent == confirmed: "DELUGE \(confirmed)"
        case (let sent?, _): "SENT \(sent)"
        default: "—"
        }
    }
    private func showTarget() {
        var lines = [link.summary,
                     "Sends on MIDI Follow A, ch \(link.channel). Notes → the clip last opened on the Deluge; knobs → the clip open, "
                     + "or the one held in SONG view."]
        switch settings.state {
        case .idle: lines.append("Deluge settings not read yet.")
        case .reading: lines.append("Reading the Deluge's MIDI Follow settings…")
        case .failed(let reason): lines.append(reason)
        case .loaded(let config, let at):
            let time = at.formatted(date: .omitted, time: .shortened)
            if let channel = config.channelA {
                lines.append("Deluge listens on A = ch \(channel) (read \(time)). "
                             + (config.feedsBackOnA ? "Feedback on A: knobs show its values." : "Feedback is off for A: knob values are only what this Mac sent."))
            } else {
                lines.append("MIDI Follow is OFF on the Deluge (read \(time)): nothing sent here reaches it. Press PARAMS › ENABLE MIDI FOLLOW.")
            }
        }
        if let selected = selectedTrack, Date().timeIntervalSince(selected.at) < 30 {
            lines.append("Deluge selection: Follow track \(selected.track) (from its track feedback).")
        } else if let change = lastContextChange {
            lines.append("Deluge changed clip or preset at \(change.formatted(date: .omitted, time: .standard)); knobs refreshed from it.")
        } else if !link.connected {
            lines = ["Deluge MIDI not found."]
        }
        targetText.stringValue = lines.joined(separator: "\n")
    }

    override func layout() {
        super.layout()
        let width = bounds.width, right = width
        screenTitle.frame = NSRect(x: 0, y: 0, width: 200, height: 14)
        screen.frame = NSRect(x: 0, y: 20, width: 268, height: 108)
        previous.frame = NSRect(x: 0, y: 134, width: 80, height: 30)
        next.frame = NSRect(x: 84, y: 134, width: 80, height: 30)
        presetNote.frame = NSRect(x: 170, y: 130, width: 108, height: 52)
        presetNote.font = delugeFont(9, weight: .regular)

        let column: CGFloat = 284
        targetTitle.frame = NSRect(x: column, y: 0, width: 120, height: 14)
        readSettings.frame = NSRect(x: right - 98, y: -7, width: 98, height: 26)
        paramsKey.frame = NSRect(x: right - 168, y: -7, width: 66, height: 26)
        presetKey.frame = NSRect(x: right - 238, y: -7, width: 66, height: 26)
        songKey.frame = NSRect(x: column, y: 20, width: 58, height: 30)
        clipKey.frame = NSRect(x: column + 62, y: 20, width: 58, height: 30)
        affectKey.frame = NSRect(x: column + 124, y: 20, width: right - column - 124, height: 30)
        targetText.frame = NSRect(x: column, y: 56, width: right - column, height: 116)

        let controls: CGFloat = 186
        play.frame = NSRect(x: 0, y: controls, width: 150, height: 120)
        playNote.frame = NSRect(x: 0, y: controls + 124, width: 160, height: 40)
        let knobX: CGFloat = 178, knob = DelugeFollowSection.knobSize
        topKnob.frame = NSRect(x: knobX, y: controls, width: knob.width + 10, height: knob.height + 10)
        topValue.frame = NSRect(x: knobX - 10, y: controls + 78, width: knob.width + 30, height: 12)
        bottomKnob.frame = NSRect(x: knobX, y: controls + 94, width: knob.width + 10, height: knob.height + 10)
        bottomValue.frame = NSRect(x: knobX - 10, y: controls + 172, width: knob.width + 30, height: 12)
        emptyBottom.frame = NSRect(x: knobX, y: controls + 124, width: knob.width + 10, height: 14)
        let pairX: CGFloat = 270
        for (index, key) in pairKeys.enumerated() {
            key.frame = NSRect(x: pairX, y: controls + CGFloat(index) * 34, width: right - pairX, height: 32)
        }

        keyboard.frame = NSRect(x: 0, y: 380, width: width, height: DelugeKeyboard.height)
        legend.frame = NSRect(x: 0, y: Self.height - 26, width: width, height: 26)
    }
}

/// Two octaves of keys plus OCT − / +, playing on MIDI Follow channel A (note on at press, off at release).
final class DelugeKeyboard: NSView {
    static let height: CGFloat = 78
    private let link: DelugeFollowLink
    private var keys: [DelugeNotePad] = []
    private let octaveDown = NSButton(title: "OCT −", target: nil, action: nil)
    private let octaveUp = NSButton(title: "OCT +", target: nil, action: nil)
    private let octaveLabel = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private var octave: Int {
        get { monitorDefaults.object(forKey: DelugeFollow.octaveKey) as? Int ?? DelugeFollow.defaultSynthOctave }
        set { monitorDefaults.set(max(0, min(8, newValue)), forKey: DelugeFollow.octaveKey) }
    }
    private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    private static let blackSteps: Set<Int> = [1, 3, 6, 8, 10]
    override var isFlipped: Bool { true }

    init(link: DelugeFollowLink) {
        self.link = link
        super.init(frame: .zero)
        title.attributedStringValue = NSAttributedString(string: "KEYS", attributes: [
            .font: delugeFont(10, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent(0.6), .kern: 1.4])
        keys = (0...(12 * DelugeFollow.synthOctaves)).map { step in
            let key = DelugeNotePad(title: "", target: nil, action: nil)
            applyDelugePad(key, fontSize: 11)
            if Self.blackSteps.contains(step % 12) { (key.cell as? DelugePadCell)?.dark = true }
            key.onPress = { [weak link] in link?.note($0, on: true) }
            key.onRelease = { [weak link] in link?.note($0, on: false) }
            return key
        }
        for (key, delta) in [(octaveDown, -1), (octaveUp, 1)] {
            applyDelugePad(key, fontSize: 10)
            key.tag = delta; key.target = self; key.action = #selector(octaveStepped(_:))
        }
        octaveLabel.font = delugeFont(10, weight: .semibold); octaveLabel.textColor = delugeCream; octaveLabel.alignment = .center
        ([title] + keys + [octaveDown, octaveUp, octaveLabel]).forEach(addSubview)
        showOctave()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var notes: [Int] { keys.map(\.note) }
    @objc private func octaveStepped(_ sender: NSButton) { octave += sender.tag; showOctave() }
    private func showOctave() {
        let base = 12 * (octave + 1)
        for (step, key) in keys.enumerated() {
            key.note = base + step
            key.title = step % 12 == 0 ? "\(Self.names[0])\(octave + step / 12)" : ""
            key.toolTip = "\(Self.names[step % 12])\(octave + step / 12) · note \(base + step)"
        }
        octaveLabel.stringValue = "C\(octave)–C\(octave + DelugeFollow.synthOctaves)"
        octaveDown.isEnabled = octave > 0; octaveUp.isEnabled = octave < 8
    }
    override func layout() {
        super.layout()
        title.frame = NSRect(x: 0, y: 0, width: 120, height: 14)
        octaveDown.frame = NSRect(x: bounds.width - 190, y: -7, width: 60, height: 26)
        octaveLabel.frame = NSRect(x: bounds.width - 130, y: 0, width: 66, height: 14)
        octaveUp.frame = NSRect(x: bounds.width - 60, y: -7, width: 60, height: 26)
        // Piano: white keys share the width; black keys sit on the upper half between them.
        let whites = keys.indices.filter { !Self.blackSteps.contains($0 % 12) }
        let whiteWidth = bounds.width / CGFloat(whites.count), top: CGFloat = 20, height = bounds.height - top
        for (position, step) in whites.enumerated() {
            keys[step].frame = NSRect(x: CGFloat(position) * whiteWidth, y: top, width: whiteWidth, height: height)
        }
        for step in keys.indices where Self.blackSteps.contains(step % 12) {
            let left = whites.firstIndex(of: step - 1) ?? 0
            keys[step].frame = NSRect(x: (CGFloat(left) + 0.62) * whiteWidth, y: top - 2, width: whiteWidth * 0.76, height: height * 0.5)
            addSubview(keys[step], positioned: .above, relativeTo: nil)
        }
    }
}

/// Value bookkeeping, burst detection, CC resolution and layout; returns one PASS line.
func delugeSynthPageSelfTest() -> String {
    var values = DelugeParamValues()
    values.sent(74, 90)
    precondition(values[74].pending && values[74].shown == 90, "a sent value is pending")
    values.reported(74, 88)
    precondition(!values[74].pending && values[74].shown == 88 && values[74].sent == nil, "a report replaces what was sent")
    values.sent(74, 88)
    precondition(!values[74].pending, "sending the confirmed value is not pending")
    values.reported(7, 100); values.sent(10, 64)
    values.keepOnly([7])
    precondition(values[7].confirmed == 100 && values[74].shown == nil && values[10].shown == nil, "a burst forgets what it didn't re-send")

    var burst = DelugeFeedbackBurst()
    precondition(burst.add(7, at: 0) == nil && burst.add(10, at: 0.01) == nil && burst.add(74, at: 0.02) == nil, "three CCs are no burst")
    precondition(burst.add(71, at: 0.03) == [7, 10, 74, 71], "four close together are")
    precondition(burst.add(73, at: 1) == nil, "a late CC starts a new group")

    precondition(DelugeSynthParams.cutoff.cc(in: nil) == 74, "firmware default without the card file")
    let remapped = DelugeFollowConfig(channels: ["a": 15], feedback: "a", ccByParam: ["lpfFrequency": 20, "volumePostFX": 7])
    precondition(DelugeSynthParams.cutoff.cc(in: remapped) == 20 && DelugeSynthParams.pan.cc(in: remapped) == 0xFF, "card map wins; missing = unmapped")
    precondition(DelugeSynthParams.pairs.count == 5 && DelugeSynthParams.pairs[4].bottom == nil, "five pairs, delay time alone")

    let link = DelugeFollowLink()
    let page = DelugeSynthPage(link: link)
    page.frame = NSRect(x: 0, y: 0, width: 520, height: DelugeSynthPage.height); page.layoutSubtreeIfNeeded()
    precondition(page.subviews.allSatisfy { page.bounds.insetBy(dx: -1, dy: -8).contains($0.frame) }, "controls inside the page")
    let keyboard = page.subviews.compactMap { $0 as? DelugeKeyboard }.first
    precondition(keyboard?.notes.count == 25 && Set(keyboard?.notes ?? []).count == 25, "two octaves + top C")
    let disabled = page.subviews.compactMap { $0 as? NSButton }.filter { !$0.isEnabled }.map(\.title)
    precondition(Set(disabled) == ["‹  PREV", "NEXT  ›", "SONG", "CLIP", "AFFECT ENTIRE"], "unsupported keys are disabled")
    let channel = link.channel
    page.received(channel: channel, cc: 7, value: 99)
    precondition(page.values[7].confirmed == 99, "feedback on channel A confirms")
    page.received(channel: channel % 16 + 1, cc: 10, value: 5)
    precondition(page.values[10].confirmed == nil, "other channels never set knob values")
    page.showTransport(playing: true, sent: true)
    precondition((page.subviews.compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("PLAY") }?.cell as? DelugePadCell)?.lit == false,
                 "PLAY is not lit from a sent Start")
    return "PASS: Deluge SYNTH page: sent vs confirmed values, feedback burst, card CC map, 5 knob pairs, unsupported keys disabled"
}
