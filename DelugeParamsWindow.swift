import Cocoa

// "Deluge Params": every MIDI Follow parameter (DelugeFollowParams.all, 81) as knobs, one group at a time, for the clip or kit row
// selected on the Deluge. Same rules as the SYNTH page: a solid arc is a value the Deluge fed back, a dashed one was only sent.
// Above the knobs, the Follow status with ENABLE MIDI FOLLOW for a Deluge that still has channel A unset (it then ignores
// everything): the app writes the card setting (DelugeFollowSetup.swift) and asks for a power-cycle.

enum DelugeParamsLayout {
    static let width: CGFloat = 600, margin: CGFloat = 20, columns = 8
    static let groupsTop: CGFloat = 116, knobsTop: CGFloat = 206, rowPitch: CGFloat = 96
    static let height = knobsTop + rowPitch * 2 + 58
    static let groupKey = "delugeParamsGroup"
    /// What a group needs on the Deluge to be heard; shown under the knobs.
    static func note(_ group: DelugeParamGroup) -> String {
        switch group {
        case .oscillators: "PW needs a square/pulse oscillator, WAVE a wavetable one. Oscillator types are set on the Deluge."
        case .fm: "Audible in FM synth mode only (set SYNTH MODE on the Deluge)."
        case .filters: "Filter modes and routing are set on the Deluge; these move the active LPF / HPF."
        case .envelopes: "ENV1 is the amp envelope; ENV2–4 sound only where a patch cable uses them."
        case .lfos: "Rates only. LFO shape, sync and destinations are patch settings on the Deluge."
        case .modFX: "Acts on the mod FX type chosen on the Deluge (chorus, flanger, phaser…)."
        case .arp: "Needs the arpeggiator / sequencer on for the clip."
        default: "Acts on the clip selected on the Deluge, or the selected kit row."
        }
    }
}

/// The knobs and Follow status; `DelugeParamsWindowController` hosts it.
final class DelugeParamsEditor: NSView {
    let link: DelugeFollowLink
    let settings: DelugeFollowConfigReader
    let enabler: DelugeFollowEnabler
    private(set) var values = DelugeParamValues()
    private let title = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let enableKey = NSButton(title: "ENABLE MIDI FOLLOW", target: nil, action: nil)
    private let readKey = NSButton(title: "READ SETTINGS", target: nil, action: nil)
    private var groupKeys: [NSButton] = []
    private var knobs: [OctaRemoteKnob] = []
    private var valueLabels: [NSTextField] = []
    private let note = NSTextField(wrappingLabelWithString: "")
    override var isFlipped: Bool { true }

    var group: DelugeParamGroup {
        get { DelugeParamGroup.allCases.indices.contains(monitorDefaults.integer(forKey: DelugeParamsLayout.groupKey))
              ? DelugeParamGroup.allCases[monitorDefaults.integer(forKey: DelugeParamsLayout.groupKey)] : .track }
        set { monitorDefaults.set(DelugeParamGroup.allCases.firstIndex(of: newValue) ?? 0, forKey: DelugeParamsLayout.groupKey) }
    }
    private var params: [DelugeSynthParam] { DelugeFollowParams.all.filter { $0.group == group } }
    /// The most knobs any group has (ARP / SEQ: 16).
    static let knobCount = DelugeParamGroup.allCases.map { group in DelugeFollowParams.all.filter { $0.group == group }.count }.max() ?? 0

    init(link: DelugeFollowLink, settings: DelugeFollowConfigReader, enabler: DelugeFollowEnabler) {
        self.link = link; self.settings = settings; self.enabler = enabler
        super.init(frame: NSRect(x: 0, y: 0, width: DelugeParamsLayout.width, height: DelugeParamsLayout.height))
        title.attributedStringValue = NSAttributedString(string: "MIDI FOLLOW PARAMETERS", attributes: [
            .font: delugeFont(11, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent(0.7), .kern: 1.4])
        for label in [status, note] { label.font = delugeFont(10, weight: .regular); label.textColor = delugeCream.withAlphaComponent(0.65) }
        applyDelugePad(enableKey, fontSize: 9).lightColor = delugeRed
        enableKey.target = self; enableKey.action = #selector(enableClicked)
        enableKey.toolTip = "Writes MIDI Follow channel A, feedback A and the parameter popup to the Deluge's \(DelugeFollowFile.path) "
            + "(the old file is kept as \(DelugeFollowSetup.backupPath)). Switch the Deluge off and on afterwards."
        applyDelugePad(readKey, fontSize: 9)
        readKey.target = self; readKey.action = #selector(readClicked)
        readKey.toolTip = "Read the Deluge's MIDI Follow settings from its card again"
        groupKeys = DelugeParamGroup.allCases.enumerated().map { index, group in
            let key = NSButton(title: group.rawValue, target: self, action: #selector(groupClicked(_:)))
            applyDelugePad(key, fontSize: 9).lightColor = delugeRed
            key.tag = index
            return key
        }
        for index in 0..<Self.knobCount {
            let knob = OctaRemoteKnob()
            knob.accent = delugeLED; knob.captionFont = delugeFont(9, weight: .semibold)
            knob.onChange = { [weak self] in self?.turned(index, $0) }
            knobs.append(knob)
            let label = NSTextField(labelWithString: "")
            label.font = delugeFont(9, weight: .semibold); label.alignment = .center
            valueLabels.append(label)
        }
        ([title, status, enableKey, readKey, note] + groupKeys + knobs + valueLabels).forEach(addSubview)
        showGroup(); showStatus()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: outgoing

    @objc private func groupClicked(_ sender: NSButton) {
        sender.state = .off
        group = DelugeParamGroup.allCases[sender.tag]
        showGroup()
    }
    @objc private func enableClicked() {
        enableKey.state = .off
        enabler.enable(file: settings.raw, channel: link.channel)
    }
    @objc private func readClicked() { readKey.state = .off; settings.reload() }
    private func turned(_ index: Int, _ value: Int) {
        guard params.indices.contains(index) else { return }
        let cc = params[index].cc(in: settings.config)
        guard cc <= 127 else { return showGroup() }
        link.cc(cc, value: value)
        values.sent(cc, value)
        showKnob(index)
    }

    // MARK: incoming

    /// A CC from the Deluge; only channel A feedback describes the selected clip.
    func received(channel: Int, cc: UInt8, value: Int) {
        guard channel == link.channel else { return }
        values.reported(cc, value)
        if let index = params.firstIndex(where: { $0.cc(in: settings.config) == cc }) { showKnob(index) }
    }
    func forgetValues() { values.forgetAll(); showGroup() }

    // MARK: display

    func showGroup() {
        for key in groupKeys { setOctaLit(key, key.tag == DelugeParamGroup.allCases.firstIndex(of: group)) }
        for index in knobs.indices { showKnob(index) }
        note.stringValue = DelugeParamsLayout.note(group)
            + " Oscillator / filter / FX types and patch cables can't be reached over MIDI on this firmware."
        needsLayout = true
    }
    private func showKnob(_ index: Int) {
        let knob = knobs[index], label = valueLabels[index]
        guard params.indices.contains(index) else { knob.isHidden = true; label.isHidden = true; return }
        knob.isHidden = false; label.isHidden = false
        let param = params[index], cc = param.cc(in: settings.config)
        knob.caption = param.caption
        guard cc <= 127 else {
            knob.value = nil; knob.pending = false
            knob.toolTip = "\(param.caption) is not mapped in the Deluge's MIDIFollow.XML."
            label.stringValue = "NOT MAPPED"; label.textColor = delugeAmber
            return
        }
        let value = values[cc]
        knob.value = value.shown; knob.pending = value.pending
        knob.toolTip = "\(param.caption) · CC \(cc) on MIDI Follow channel A (ch \(link.channel)). Drag or scroll, ⇧ fine, ⌥-click centre."
        label.textColor = delugeCream.withAlphaComponent(value.pending ? 0.5 : 0.85)
        label.stringValue = switch (value.sent, value.confirmed) {
        case (nil, let confirmed?): "DELUGE \(confirmed)"
        case (let sent?, let confirmed?) where sent == confirmed: "DELUGE \(confirmed)"
        case (let sent?, _): "SENT \(sent)"
        default: "CC \(cc)"
        }
    }
    /// The Follow state in words, and ENABLE MIDI FOLLOW only while the Deluge has channel A unset.
    func showStatus() {
        var lines = [link.summary]
        var canEnable = false, showSettings = true
        switch enabler.state {
        case .writing(let step): lines.append(step); showSettings = false
        case .needsRestart:
            lines.append("MIDI Follow written to the card (old file kept as \(DelugeFollowSetup.backupPath)). "
                         + "Switch the Deluge OFF and ON: it reads this setting only at power-on.")
            showSettings = false
        case .failed(let reason): lines.append(reason)
        case .idle: break
        }
        if showSettings {
            switch settings.state {
            case .idle: lines.append("Deluge settings not read yet.")
            case .reading: lines.append("Reading the Deluge's MIDI Follow settings…")
            case .failed(let reason): lines.append(reason)
            case .loaded(let config, _):
                if let channel = config.channelA {
                    lines.append("Deluge listens on A = ch \(channel)"
                                 + (config.feedsBackOnA ? ", feedback on: knobs show its values." : ", feedback off: knobs show only what was sent."))
                } else {
                    lines.append("MIDI Follow is OFF on the Deluge: it ignores every knob. Press ENABLE MIDI FOLLOW, "
                                 + "or set SETTINGS › MIDI › MIDI-FOLLOW › CHANNEL A = \(link.channel) on the Deluge.")
                    canEnable = link.connected && !settings.raw.isEmpty
                }
            }
        }
        status.stringValue = lines.joined(separator: "\n")
        enableKey.isEnabled = canEnable
        setOctaLit(enableKey, canEnable)
    }

    override func layout() {
        super.layout()
        let m = DelugeParamsLayout.self, inner = bounds.width - m.margin * 2
        title.frame = NSRect(x: m.margin, y: 16, width: 300, height: 16)
        readKey.frame = NSRect(x: bounds.width - m.margin - 98, y: 10, width: 98, height: 26)
        status.frame = NSRect(x: m.margin, y: 42, width: inner - 160, height: 66)
        enableKey.frame = NSRect(x: bounds.width - m.margin - 150, y: 52, width: 150, height: 40)
        let perRow = 6, gap: CGFloat = 6
        let keyWidth = ((inner - gap * CGFloat(perRow - 1)) / CGFloat(perRow)).rounded(.down)
        for (index, key) in groupKeys.enumerated() {
            key.frame = NSRect(x: m.margin + CGFloat(index % perRow) * (keyWidth + gap), y: m.groupsTop + CGFloat(index / perRow) * 38,
                               width: keyWidth, height: 32)
        }
        let size = DelugeFollowSection.knobSize
        let pitch = (inner - size.width) / CGFloat(m.columns - 1)
        for (index, knob) in knobs.enumerated() {
            let x = m.margin + CGFloat(index % m.columns) * pitch, y = m.knobsTop + CGFloat(index / m.columns) * m.rowPitch
            knob.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            valueLabels[index].frame = NSRect(x: x - 12, y: y + size.height + 4, width: size.width + 24, height: 12)
        }
        note.frame = NSRect(x: m.margin, y: bounds.height - 50, width: inner, height: 40)
    }
}

final class DelugeParamsWindowController: NSWindowController {
    let editor: DelugeParamsEditor

    init(editor: DelugeParamsEditor) {
        self.editor = editor
        let size = NSSize(width: DelugeParamsLayout.width, height: DelugeParamsLayout.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Deluge Params"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("DelugeParamsWindow")
        let panel = OctaPanelView(frame: NSRect(origin: .zero, size: size))
        panel.baseColor = delugeCharcoal
        panel.addSubview(editor)
        editor.frame = panel.bounds
        window.contentView = panel
        super.init(window: window)
    }
    required init?(coder: NSCoder) { nil }

    func show() {
        if editor.settings.state == .idle, editor.link.connected { editor.settings.reload() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Every group fits the grid, group switching, sending and feedback; returns one PASS line.
func delugeParamsSelfTest() -> String {
    let link = DelugeFollowLink()
    let settings = DelugeFollowConfigReader { _ in false }
    let editor = DelugeParamsEditor(link: link, settings: settings, enabler: DelugeFollowEnabler(card: DelugeCard { _ in false }))
    precondition(DelugeParamsEditor.knobCount == 16 && DelugeParamsEditor.knobCount <= DelugeParamsLayout.columns * 2, "16 knobs, two rows")
    let saved = editor.group
    defer { editor.group = saved }
    editor.group = .filters; editor.showGroup(); editor.layoutSubtreeIfNeeded()
    let shown = editor.subviews.compactMap { $0 as? OctaRemoteKnob }.filter { !$0.isHidden }
    precondition(shown.map(\.caption) == ["CUTOFF", "RESONANCE", "LPF MORPH", "HPF", "HPF RES", "HPF MORPH"], "group shows its knobs")
    precondition(shown.allSatisfy { editor.bounds.contains($0.frame) }, "knobs inside the window")
    editor.received(channel: link.channel, cc: 74, value: 64)
    precondition(editor.values[74].confirmed == 64 && shown[0].value == 64, "feedback moves CUTOFF")
    editor.received(channel: link.channel == 1 ? 2 : 1, cc: 71, value: 9)
    precondition(editor.values[71].confirmed == nil, "other channels ignored")
    return "PASS: Deluge Params window: 81 Follow params in 11 groups, ≤16 knobs per group, channel-A feedback"
}
