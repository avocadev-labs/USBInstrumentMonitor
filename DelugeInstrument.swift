import Cocoa
import CoreMIDI

// KIT section of the Deluge panel and the MIDI link it shares with the SYNTH page (DelugeSynthPage.swift). Both drive the Deluge's MIDI Follow (community firmware): notes and CCs on
// the Follow channel go to whichever clip is selected on the machine, so the app never needs to know the song.
// CC numbers are the firmware's defaults (src/deluge/io/midi/midi_follow.cpp `initDefaultMappings`); kit notes start at
// its default kit root note 36. The machine must listen on the same channel: SETTINGS › MIDI › MIDI-FOLLOW › CHANNEL A.

enum DelugeFollow {
    static let defaultChannel = 15
    static let kitRootNote = 36
    static let kitRows = 16
    static let velocity: UInt8 = 100
    /// Lowest synth key = C of this octave (MIDI 48 = C3 on the Deluge).
    static let defaultSynthOctave = 3
    static let synthOctaves = 2
    static let channelKey = "delugeFollowChannel"
    static let octaveKey = "delugeSynthOctave"
}

/// One knob: its caption and the MIDI Follow CC it sends.
struct DelugeFollowParam {
    let caption: String
    let cc: UInt8

    /// A knob for a Follow table entry (DelugeFollowParams.swift), with its own short caption.
    init(caption: String, fileName: String) {
        self.caption = caption
        cc = DelugeFollowParams.named(fileName).defaultCC
    }
}

/// Kit with no row selected (AFFECT ENTIRE) takes the kit-level CCs; a selected row takes the sound CCs, which share numbers.
let delugeKitParams = [DelugeFollowParam(caption: "VOL", fileName: "volumePostFX"), DelugeFollowParam(caption: "PAN", fileName: "pan"),
                       DelugeFollowParam(caption: "LPF", fileName: "lpfFrequency"), DelugeFollowParam(caption: "RES", fileName: "lpfResonance"),
                       DelugeFollowParam(caption: "HPF", fileName: "hpfFrequency"), DelugeFollowParam(caption: "REVERB", fileName: "reverbAmount"),
                       DelugeFollowParam(caption: "DELAY", fileName: "delayFeedback"), DelugeFollowParam(caption: "CRUSH", fileName: "bitcrushAmount")]

/// True for any CoreMIDI endpoint whose display name contains "deluge".
func isDelugeEndpoint(_ endpoint: MIDIEndpointRef) -> Bool {
    var name: Unmanaged<CFString>?
    guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let value = name?.takeRetainedValue() else { return false }
    return (value as String).lowercased().contains("deluge")
}

/// Note and CC messages on one MIDI Follow channel.
/// - Parameter channel: 1–16.
func delugeNoteMessage(_ note: Int, on: Bool, channel: Int) -> [UInt8] {
    [(on ? 0x90 : 0x80) | UInt8((channel - 1) & 0x0F), UInt8(note & 0x7F), on ? DelugeFollow.velocity : 0]
}
func delugeCCMessage(_ cc: UInt8, value: Int, channel: Int) -> [UInt8] {
    [0xB0 | UInt8((channel - 1) & 0x0F), cc & 0x7F, UInt8(max(0, min(127, value)))]
}

/// Sends notes / CCs to the Deluge's Port 1 and reports every CC it sends back, with its channel
/// (MIDI Follow feedback when enabled on the machine: channel A, or a Follow track channel).
/// Also carries the SYNTH page's sysex requests, hands every complete sysex reply to `sysexReceived`, and keeps
/// `state` (identity + ping, DelugeDevice.swift) so the pages can tell "port present" from "Deluge answering".
final class DelugeFollowLink {
    var channel: Int {
        get { let saved = monitorDefaults.integer(forKey: DelugeFollow.channelKey); return (1...16).contains(saved) ? saved : DelugeFollow.defaultChannel }
        set { monitorDefaults.set(max(1, min(16, newValue)), forKey: DelugeFollow.channelKey) }
    }
    /// Channel 1–16, CC number, value.
    var ccReceived: ((Int, UInt8, Int) -> Void)?
    var sysexReceived: (([UInt8]) -> Void)?
    var connectionChanged: ((Bool) -> Void)?
    var stateChanged: ((DelugeLinkState) -> Void)?
    private(set) var connected = false { didSet { if connected != oldValue { connectionChanged?(connected) } } }
    var state: DelugeLinkState { health.state }
    /// Display name of the port sent to ("Deluge Port 1"), empty when absent.
    private(set) var portName = ""
    private var client = MIDIClientRef(), input = MIDIPortRef(), output = MIDIPortRef()
    private var sources: [MIDIEndpointRef] = []
    private var destination = MIDIEndpointRef()
    /// Running-status parser state for incoming bytes.
    private var status: UInt8 = 0
    private var data: [UInt8] = []
    private var assembler = SysExAssembler()
    private var health = DelugeLinkHealth() { didSet { if health.state != oldValue.state { stateChanged?(health.state) } } }
    private var repeats = DelugeRepeatFilter()
    private var pinger: Timer?

    init() {
        MIDIClientCreateWithBlock("Deluge Follow" as CFString, &client) { [weak self] _ in DispatchQueue.main.async { self?.connect() } }
        MIDIOutputPortCreate(client, "Follow out" as CFString, &output)
        MIDIInputPortCreateWithBlock(client, "Follow feedback" as CFString, &input) { [weak self] list, _ in self?.receive(list) }
        connect()
    }
    /// Starts identifying and pinging the Deluge. Only the live panel calls it, so self-tests and renders send no sysex.
    func start() {
        guard pinger == nil else { return }
        pinger = Timer.scheduledTimer(withTimeInterval: DelugeDevice.pingInterval, repeats: true) { [weak self] _ in self?.ping() }
        health.ports(found: connected).forEach { sendSysEx($0) }
    }
    deinit {
        pinger?.invalidate()
        sources.forEach { MIDIPortDisconnectSource(input, $0) }
        MIDIPortDispose(input); MIDIPortDispose(output); MIDIClientDispose(client)
    }
    func connect() {
        let found = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter(isDelugeEndpoint)
        let destinations = (0..<MIDIGetNumberOfDestinations()).map { MIDIGetDestination($0) }
        let names = destinations.map(delugeEndpointName)
        let index = delugePortIndex(names, port: DelugeDevice.followPort)
        destination = index.map { destinations[$0] } ?? 0
        portName = index.map { names[$0] } ?? ""
        if found != sources {
            sources.forEach { MIDIPortDisconnectSource(input, $0) }
            sources = found
            sources.forEach { MIDIPortConnectSource(input, $0, nil) }
        }
        if destination == 0 { repeats.reset() }
        connected = destination != 0
        if pinger != nil { health.ports(found: connected).forEach { sendSysEx($0) } }
    }
    private func ping() { health.tick().forEach { sendSysEx($0) } }
    func note(_ note: Int, on: Bool) { self.note(note, on: on, channel: channel) }
    /// A note on a channel other than Follow A (the MIDI page's learned commands).
    func note(_ note: Int, on: Bool, channel: Int) {
        sendMIDIBytes(delugeNoteMessage(note, on: on, channel: channel), port: output, to: destination)
    }
    func cc(_ cc: UInt8, value: Int) {
        guard repeats.shouldSend(channel: channel, cc: cc, value: value, at: ProcessInfo.processInfo.systemUptime) else { return }
        sendMIDIBytes(delugeCCMessage(cc, value: value, channel: channel), port: output, to: destination)
    }
    @discardableResult func sendSysEx(_ message: [UInt8]) -> Bool { sendMIDIBytes(message, port: output, to: destination) }

    /// One line for the pages: which port, and whether the Deluge answers.
    var summary: String {
        switch state {
        case .absent: connected ? "\(portName): not checked yet." : "Deluge MIDI not found."
        case .silent: "\(portName): found, but the Deluge doesn't answer sysex (identity / ping)."
        case .online(let version?): "Deluge firmware \(version.text) · \(portName) · answering."
        case .online(nil): "Deluge · \(portName) · answering (firmware version not reported yet)."
        }
    }

    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        var changes: [(Int, UInt8, Int)] = []
        var messages: [[UInt8]] = []
        consumeMIDIPackets(list) { byte, _ in
            if byte >= 0xF8 { return }
            if let message = assembler.receive(byte) { messages.append(message) }
            if byte & 0x80 != 0 { status = byte; data.removeAll(); return }
            guard status & 0xF0 == 0xB0 else { return }
            data.append(byte)
            guard data.count == 2 else { return }
            changes.append((Int(status & 0x0F) + 1, data[0], Int(data[1])))
            data.removeAll()
        }
        guard !changes.isEmpty || !messages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            changes.forEach { self?.ccReceived?($0.0, $0.1, $0.2) }
            messages.forEach { message in self?.health.received(message); self?.sysexReceived?(message) }
        }
    }
}

/// A Deluge pad that plays while held: note on at mouse down, note off at mouse up.
final class DelugeNotePad: NSButton {
    var note = 0
    var onPress: ((Int) -> Void)?
    var onRelease: ((Int) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        onPress?(note)
        super.mouseDown(with: event) // tracks until mouse up, keeping the pressed look
        onRelease?(note)
    }
}

/// Shared layout for both sections: section title, caption and a row of eight knobs.
class DelugeFollowSection: NSView {
    static let knobSize = NSSize(width: 54, height: 66)
    let link: DelugeFollowLink
    let title = NSTextField(labelWithString: "")
    let caption = NSTextField(wrappingLabelWithString: "")
    let params: [DelugeFollowParam]
    private(set) var knobs: [OctaRemoteKnob] = []
    override var isFlipped: Bool { true }

    init(title text: String, params: [DelugeFollowParam], link: DelugeFollowLink) {
        self.link = link
        self.params = params
        super.init(frame: .zero)
        title.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: delugeFont(10, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent(0.6), .kern: 1.4])
        caption.font = delugeFont(10, weight: .regular); caption.textColor = delugeCream.withAlphaComponent(0.6)
        for param in params {
            let knob = OctaRemoteKnob()
            knob.caption = param.caption; knob.accent = delugeLED; knob.captionFont = delugeFont(9, weight: .semibold)
            knob.toolTip = "\(param.caption) · CC \(param.cc) on the MIDI Follow channel. Drag or scroll, ⇧ fine, ⌥-click centre."
            knob.onChange = { [weak link] value in link?.cc(param.cc, value: value) }
            knobs.append(knob)
        }
        ([title, caption] + knobs).forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Feedback from the machine moves every knob mapped to that CC.
    func show(cc: UInt8, value: Int) {
        for (knob, param) in zip(knobs, params) where param.cc == cc { knob.value = value }
    }
    /// Places the eight knobs evenly across `width`, from `top`.
    func layoutKnobs(top: CGFloat) {
        let size = Self.knobSize, pitch = (bounds.width - size.width) / CGFloat(max(1, knobs.count - 1))
        for (index, knob) in knobs.enumerated() { knob.frame = NSRect(x: CGFloat(index) * pitch, y: top, width: size.width, height: size.height) }
    }
    func styledPad(_ title: String, note: Int) -> DelugeNotePad {
        let pad = DelugeNotePad(title: title, target: nil, action: nil)
        applyDelugePad(pad, fontSize: 11)
        pad.note = note
        pad.onPress = { [weak self] in self?.link.note($0, on: true) }
        pad.onRelease = { [weak self] in self?.link.note($0, on: false) }
        return pad
    }
}

/// KIT: 16 row pads (row 1 = kit root note, bottom left like the machine) and the kit knobs.
final class DelugeKitSection: DelugeFollowSection {
    static let height: CGFloat = 196
    private var pads: [DelugeNotePad] = []
    let channelLabel = NSTextField(labelWithString: "")
    let channelStepper = NSStepper()
    let paramsKey = NSButton(title: "PARAMS", target: nil, action: nil)
    /// Opens the Deluge Params window; set by the panel.
    var onParams: (() -> Void)?

    init(link: DelugeFollowLink) {
        super.init(title: "KIT", params: delugeKitParams, link: link)
        pads = (0..<DelugeFollow.kitRows).map { row in
            let pad = styledPad("\(row + 1)", note: DelugeFollow.kitRootNote + row)
            pad.toolTip = "Row \(row + 1) of the selected kit (note \(DelugeFollow.kitRootNote + row))"
            return pad
        }
        channelLabel.font = delugeFont(10, weight: .semibold); channelLabel.textColor = delugeCream; channelLabel.alignment = .right
        channelStepper.minValue = 1; channelStepper.maxValue = 16; channelStepper.increment = 1
        channelStepper.integerValue = link.channel
        channelStepper.target = self; channelStepper.action = #selector(channelStepped)
        channelStepper.toolTip = "The channel this Mac sends on. Set the same one on the Deluge: SETTINGS › MIDI › MIDI-FOLLOW › CHANNEL A."
        applyDelugePad(paramsKey, fontSize: 9).lightColor = delugeRed
        paramsKey.target = self; paramsKey.action = #selector(paramsClicked)
        paramsKey.toolTip = "All MIDI Follow parameters for the selected kit row (needs SELECT KIT ROW on the Deluge to pick it from here)"
        (pads + [channelLabel, channelStepper, paramsKey]).forEach(addSubview)
        showChannel()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func channelStepped() { link.channel = channelStepper.integerValue; showChannel() }
    @objc private func paramsClicked() { paramsKey.state = .off; onParams?() }
    func showChannel() {
        channelLabel.stringValue = "MIDI FOLLOW CH \(link.channel)"
        caption.stringValue = link.connected
            ? link.summary + " Plays and edits the selected clip once SETTINGS › MIDI › MIDI-FOLLOW › CHANNEL A = \(link.channel)."
            : link.summary
    }
    override func layout() {
        super.layout()
        title.frame = NSRect(x: 0, y: 0, width: 120, height: 14)
        channelStepper.frame = NSRect(x: bounds.width - 19, y: -6, width: 19, height: 26)
        channelLabel.frame = NSRect(x: bounds.width - 180, y: 0, width: 156, height: 14)
        paramsKey.frame = NSRect(x: 48, y: -7, width: 66, height: 26)
        let gap: CGFloat = 6, columns: CGFloat = 8, padHeight: CGFloat = 34
        let width = ((bounds.width - gap * (columns - 1)) / columns).rounded(.down)
        for (row, pad) in pads.enumerated() {
            let column = CGFloat(row % 8), line: CGFloat = row < 8 ? 1 : 0 // rows 1–8 on the bottom line
            pad.frame = NSRect(x: column * (width + gap), y: 22 + line * (padHeight + 2), width: width, height: padHeight)
        }
        layoutKnobs(top: 96)
        caption.frame = NSRect(x: 0, y: 166, width: bounds.width, height: 28)
    }
}

extension LaneControls {
    /// Adds the SYNTH and KIT pages; both share one MIDI link. PLAY on the SYNTH page uses the panel's transport.
    func installDelugeInstrument(in view: NSView) {
        let link = DelugeFollowLink()
        let kit = DelugeKitSection(link: link), synth = DelugeSynthPage(link: link), commands = DelugeCommandsSection(link: link)
        let card = DelugeCard(send: { [weak link] in link?.sendSysEx($0) ?? false })
        let enabler = DelugeFollowEnabler(card: card)
        let params = DelugeParamsWindowController(editor: DelugeParamsEditor(link: link, settings: synth.settings, enabler: enabler))
        let preset = DelugePresetWindowController(editor: DelugePresetEditor(card: card))
        let editor = params.editor
        link.ccReceived = { [weak kit, weak synth, weak link] channel, cc, value in
            if channel == link?.channel { kit?.show(cc: cc, value: value) }
            synth?.received(channel: channel, cc: cc, value: value)
            editor.received(channel: channel, cc: cc, value: value)
        }
        link.sysexReceived = { [weak synth] in synth?.mirror.receive($0); synth?.settings.receive($0); card.receive($0) }
        link.connectionChanged = { [weak kit, weak synth] connected in
            kit?.showChannel(); synth?.connectionChanged(connected)
            editor.forgetValues()
            // A Deluge switched off and on comes back as a new connection, running on the file just written.
            if connected { enabler.deviceRestarted(); synth?.settings.reload() }
            editor.showStatus()
        }
        link.stateChanged = { [weak kit, weak synth] _ in kit?.showChannel(); synth?.linkStateChanged(); editor.showStatus() }
        let synthSettingsChanged = synth.settings.changed
        synth.settings.changed = { synthSettingsChanged?(); editor.showGroup(); editor.showStatus() }
        enabler.changed = { [weak synth] in
            editor.showStatus()
            if enabler.state == .needsRestart { synth?.settings.reload() }
        }
        synth.onParams = { params.show() }
        synth.onPreset = { preset.show() }
        kit.onParams = { params.show() }
        delugeParams = params; delugePreset = preset
        link.start()
        synth.onTransport = { [weak self] start in self?.sendTransport(tag: start ? 0 : 2) }
        [synth, kit, commands].forEach(view.addSubview)
        delugeKit = kit; delugeSynth = synth; delugeCommands = commands
    }
}

/// Notes, CCs and the kit pad layout; returns one PASS line.
func delugeInstrumentSelfTest() -> String {
    precondition(delugeNoteMessage(36, on: true, channel: 15) == [0x9E, 36, DelugeFollow.velocity], "Follow note on")
    precondition(delugeNoteMessage(36, on: false, channel: 15) == [0x8E, 36, 0], "Follow note off")
    precondition(delugeCCMessage(74, value: 200, channel: 1) == [0xB0, 74, 127], "Follow CC clamps")
    let link = DelugeFollowLink()
    let kit = DelugeKitSection(link: link)
    kit.frame = NSRect(x: 0, y: 0, width: 520, height: DelugeKitSection.height); kit.layoutSubtreeIfNeeded()
    let pads = kit.subviews.compactMap { $0 as? DelugeNotePad }
    precondition(pads.map(\.note) == Array(36...51), "kit rows = notes 36–51")
    precondition(pads[0].frame.minY > pads[8].frame.minY, "row 1 on the bottom line (flipped view)")
    kit.show(cc: 74, value: 90)
    precondition(kit.knobs[2].value == 90 && kit.knobs[0].value == nil, "feedback moves only the matching knobs")
    precondition(kit.subviews.allSatisfy { kit.bounds.insetBy(dx: -1, dy: -8).contains($0.frame) }, "controls inside the section")
    return "PASS: Deluge KIT: MIDI Follow notes + CCs on the set channel, kit rows 36–51 bottom-up, CC feedback to knobs"
}

/// `--render-deluge <folder>`: draws the header tabs (SYNTH lit), the SYNTH page and the KIT section to `deluge-instrument.png`.
/// Nothing is clicked or sent: the screen gets a locally drawn sample frame, knobs one reported and one sent value.
func delugeRenderInstrument(to folder: URL) {
    _ = NSApplication.shared
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let link = DelugeFollowLink()
    let kit = DelugeKitSection(link: link), synth = DelugeSynthPage(link: link)
    kit.show(cc: 74, value: 96)
    synth.received(channel: link.channel, cc: 7, value: 100)
    synth.showTransport(playing: false, sent: false)
    let tabs: [NSButton] = DelugePage.allCases.map { page in
        let key = NSButton(title: page.title, target: nil, action: nil)
        if page == .routing { applyDelugePad(key, fontSize: 10) } else { applyDelugeRoundKey(key) }
        setOctaLit(key, page == .synth)
        return key
    }
    let header: CGFloat = 56, sectionsTop = header + 12
    let width: CGFloat = 560
    let height = sectionsTop + DelugeSynthPage.height + DelugeKitSection.height + 48
    let background = OctaPanelView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    background.baseColor = delugeCharcoal
    for (index, key) in tabs.enumerated() {
        key.frame = index == 0 ? panelRect(166, 12, 74, 32, panelHeight: height) : panelRect(214 + CGFloat(index) * 36, 10, 36, 36, panelHeight: height)
    }
    synth.frame = panelRect(20, sectionsTop, width - 40, DelugeSynthPage.height, panelHeight: height)
    kit.frame = panelRect(20, height - DelugeKitSection.height - 16, width - 40, DelugeKitSection.height, panelHeight: height)
    background.dividers = [panelRect(20, header, width - 40, 1, panelHeight: height)]
    (tabs + [synth, kit]).forEach(background.addSubview)
    let window = NSWindow(contentRect: background.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua); window.contentView = background
    background.layoutSubtreeIfNeeded()
    synth.mirror.receive(delugeScreenReply(delugeSampleScreenFrame(["SYNTH", "RENDER SAMPLE"])))
    guard let bitmap = background.bitmapImageRepForCachingDisplay(in: background.bounds) else { return }
    background.cacheDisplay(in: background.bounds, to: bitmap)
    try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("deluge-instrument.png"))
    print("rendered deluge-instrument.png")

    let editor = DelugeParamsEditor(link: link, settings: synth.settings, enabler: DelugeFollowEnabler(card: DelugeCard { _ in false }))
    let params = DelugeParamsWindowController(editor: editor)
    let savedGroup = editor.group
    editor.group = .arp; editor.showGroup()
    editor.received(channel: link.channel, cc: 51, value: 80)
    guard let view = params.window?.contentView else { return }
    view.layoutSubtreeIfNeeded()
    if let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("deluge-params.png"))
        print("rendered deluge-params.png")
    }
    editor.group = savedGroup

    let presetEditor = DelugePresetEditor(card: DelugeCard { _ in false })
    let presetWindow = DelugePresetWindowController(editor: presetEditor)
    let savedSection = presetEditor.section
    let sample = "<sound mode=\"subtractive\" lpfMode=\"24dB\" filterRoute=\"H2L\"><defaultParams lpfFrequency=\"0x10000000\" "
        + "lpfResonance=\"0xA2000000\" hpfFrequency=\"0x80000000\" hpfResonance=\"0x80000000\" lpfMorph=\"0x80000000\"/></sound>"
    presetEditor.load(Data(sample.utf8), from: .file(URL(fileURLWithPath: "/RENDER/03 - INIT SAW.XML")))
    presetEditor.section = .filter; presetEditor.showSection()
    if let view = presetWindow.window?.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("deluge-preset.png"))
        print("rendered deluge-preset.png")
    }
    presetEditor.section = savedSection

    let commands = DelugeCommandsSection(link: link)
    let commandsPanel = OctaPanelView(frame: NSRect(x: 0, y: 0, width: width, height: DelugeCommandsSection.height + 40))
    commandsPanel.baseColor = delugeCharcoal
    commands.frame = NSRect(x: 20, y: 20, width: width - 40, height: DelugeCommandsSection.height)
    commandsPanel.addSubview(commands)
    let commandsWindow = NSWindow(contentRect: commandsPanel.frame, styleMask: .borderless, backing: .buffered, defer: false)
    commandsWindow.appearance = NSAppearance(named: .darkAqua); commandsWindow.contentView = commandsPanel
    commandsPanel.layoutSubtreeIfNeeded()
    if let image = commandsPanel.bitmapImageRepForCachingDisplay(in: commandsPanel.bounds) {
        commandsPanel.cacheDisplay(in: commandsPanel.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("deluge-commands.png"))
        print("rendered deluge-commands.png")
    }
}

/// A 128 × 48 frame with `lines` drawn in the system font, for the render harness only (never shown as the Deluge's screen).
func delugeSampleScreenFrame(_ lines: [String]) -> [UInt8] {
    let width = DelugeScreen.width, height = DelugeScreen.height
    var gray = [UInt8](repeating: 0, count: width * height)
    gray.withUnsafeMutableBytes { raw in
        guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in lines.enumerated() {
            let size: CGFloat = index == 0 ? 9 : 14
            NSAttributedString(string: line, attributes: [.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.white])
                .draw(at: NSPoint(x: 4, y: CGFloat(height) - 12 - CGFloat(index) * 20))
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    var frame = [UInt8](repeating: 0, count: DelugeScreen.frameBytes)
    for y in 0..<height { for x in 0..<width where gray[y * width + x] > 100 { frame[(y >> 3) * width + x] |= 1 << (y & 7) } }
    return frame
}
