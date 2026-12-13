import Cocoa
import CoreAudio

// Deluge panel: header with a ROUTING key and round SYNTH · KIT · MIDI · CV tabs like the machine's own buttons (one lit at a time);
// page ROUTING = USB ROUTING (Main Mix, Mac monitoring, the song's track routing), CLOCK / TRANSPORT and MONITORING;
// SYNTH = the card's preset browser above the MIDI Follow keyboard; KIT = the MIDI Follow kit pads; MIDI = learned MIDI commands; CV is not built yet;
// the footer on every page. Two things are kept apart on purpose:
//   - the monitor pads pick which USB channel this Mac listens to (local, any time);
//   - the track matrix shows where the firmware sends each track (read from the Deluge, edited only on the Deluge).

/// Signal below this peak (about -66 dBFS) counts as silence; the Deluge sends digital zero on unused channels.
let delugeSilence: Float = 0.0005

/// Why the selected Deluge audio is or is not heard, from facts the app measured itself.
/// - Parameters:
///   - deviceFound: the Deluge USB audio input exists.
///   - cueOpen: CUE has the USB input open.
///   - streaming: audio buffers arrived in the last 0.3 s.
///   - peaks: last peak per USB channel, 0…1.
///   - selected: zero-based USB channels being monitored.
///   - volume: the monitor volume, 0…1.
///   - output: the Mac's default output device and whether it is muted; nil when unknown.
/// - Returns: one sentence for the panel, and whether it describes a problem.
func delugeDiagnosis(deviceFound: Bool, cueOpen: Bool, streaming: Bool, peaks: [Float], selected: [Int],
                     volume: Double, output: (name: String, muted: Bool)?) -> (text: String, problem: Bool) {
    guard deviceFound else { return ("No Deluge USB audio device. Check the cable, then Refresh.", true) }
    guard cueOpen else { return ("CUE is off: the USB input is closed, so nothing is metered or played.", true) }
    guard streaming else { return ("CUE is on but no audio buffers arrive from the Deluge. Refresh or replug USB.", true) }
    let active = peaks.indices.filter { peaks[$0] > delugeSilence }
    let names = { (channels: [Int]) in channels.map { String($0 + 1) }.joined(separator: ", ") }
    guard !active.isEmpty else {
        return ("Input open, all USB channels silent. On the Deluge: SELECT a track › USB › pick a channel (all are off by default).", true)
    }
    let hit = selected.filter(active.contains)
    guard !hit.isEmpty else {
        return ("Signal on USB \(names(active)), not on the selected \(names(selected)). Pick a pad with a green LED.", true)
    }
    if volume <= 0.001 { return ("Signal on USB \(names(hit)), but Volume is at 0.", true) }
    if let output = output, output.muted { return ("Signal on USB \(names(hit)), but \(output.name) is muted.", true) }
    return ("Signal on USB \(names(hit)) → \(output?.name ?? "the Mac's default output").", false)
}

/// The Mac's default output device (where the monitor plays) and its master mute; nil when CoreAudio has none.
func macDefaultOutput() -> (name: String, muted: Bool)? {
    var device = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
    var name: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    address.mSelector = kAudioObjectPropertyName
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return nil }
    var muted = UInt32(0); size = UInt32(MemoryLayout<UInt32>.size)
    address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    let hasMute = AudioObjectHasProperty(device, &address) && AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr
    return (value as String, hasMute && muted != 0)
}

/// What the panel may say about the global Main Mix on 1–2 setting: only what the Deluge reported.
/// - Returns: lamp states (nil = unknown, both dark) and the caption.
func delugeMainMixReadout(_ state: DelugeSongLink.State) -> (on: Bool?, caption: String) {
    switch state {
    case .ready(let song):
        return (song.mainMix, song.mainMix ? "Main mix on USB 1–2 · read from the Deluge" : "USB 1–2 free for tracks · read from the Deluge")
    case .unsupported:
        return (nil, "Not reported by this firmware. Set it on the Deluge: SETTINGS › USB AUDIO › MAIN.")
    case .waiting:
        return (nil, "Asking the Deluge…")
    case .disconnected:
        return (nil, "Deluge MIDI not found, state unknown.")
    }
}

/// The panel's pages, in header order: the ROUTING key, then the round keys named like the Deluge's own buttons.
enum DelugePage: Int, CaseIterable {
    case routing, synth, kit, midi, cv
    var title: String { ["ROUTING", "SYNTH", "KIT", "MIDI", "CV"][rawValue] }
    var help: String {
        ["USB routing, clock / transport and monitoring", "Play and edit the synth clip selected on the Deluge",
         "Kit pads and kit knobs via MIDI Follow", "The Deluge's learnable MIDI commands as keys", "CV / gate tracks (not built yet)"][rawValue]
    }
}

/// Deluge-only views, owned by its `LaneControls`.
final class DelugeChrome {
    let logo = DelugeLogoView()
    let wordmark = NSTextField(labelWithString: "deluge")
    let usbLamp = DelugeLamp("USB AUDIO")
    let midiLamp = DelugeLamp("MIDI")
    let connection = NSTextField(labelWithString: "")
    let routingTitle = NSTextField(labelWithString: "USB ROUTING")
    let clockTitle = NSTextField(labelWithString: "CLOCK / TRANSPORT")
    let monitoringTitle = NSTextField(labelWithString: "MONITORING")
    let mainMixLabel = NSTextField(labelWithString: "Main Mix")
    let mainMixOn = DelugeLamp("ON")
    let mainMixOff = DelugeLamp("OFF")
    let mainMixCaption = NSTextField(wrappingLabelWithString: "")
    let monitorLabel = NSTextField(labelWithString: "Monitor")
    let monitorCaption = NSTextField(wrappingLabelWithString: "On this Mac only. The Deluge's routing is not changed.")
    var modeKeys: [NSButton] = []
    /// ROUTING pad key and the round SYNTH / KIT / MIDI / CV keys in the header (tag = `DelugePage.rawValue`).
    var pageKeys: [NSButton] = []
    /// Shown on the pages that have no controls yet.
    let pageCaption = NSTextField(wrappingLabelWithString: "")
    let songCaption = NSTextField(wrappingLabelWithString: "")
    let matrix = DelugeRoutingMatrix()
    let diagnostics = NSTextField(wrappingLabelWithString: "")
    var state: DelugeSongLink.State = .disconnected
    var song: DelugeSong? { if case .ready(let song) = state { return song }; return nil }
    /// The default output is looked up at most once a second, not on every 50 ms meter tick.
    var output: (name: String, muted: Bool)?
    var outputCheckedAt: TimeInterval = 0
}

extension LaneControls {
    /// Runs first in `init`, like `adoptOctaLook`, so later configuration lands in the Deluge cells.
    func adoptDelugeLook(in view: NSView) {
        let chrome = DelugeChrome()
        delugeChrome = chrome
        octaBackground.baseColor = delugeCharcoal
        view.addSubview(octaBackground, positioned: .below, relativeTo: nil)
        for (key, symbol) in zip([transportPlay, transportContinue, transportStop], ["play.fill", "forward.fill", "stop.fill"]) {
            applyDelugePad(key, fontSize: 11, symbol: symbol)
        }
        transportPlay.title = "Play"; transportContinue.title = "Continue"; transportStop.title = "Stop"
        (transportPlay.cell as? DelugePadCell)?.lightColor = delugeSignal
        applyDelugePad(button, fontSize: 12)
        for check in [clockToggle, startMachine] {
            let cell = PanelCheckCell(); cell.fillColor = delugeLED; cell.titleFont = delugeFont(13, weight: .semibold)
            applyOctaCell(check, cell); check.setButtonType(.switch)
        }
        volume.trackFillColor = delugeLED
        chrome.wordmark.font = delugeFont(24, weight: .medium); chrome.wordmark.textColor = delugeCream
        chrome.mainMixOn.color = delugeLED; chrome.mainMixOff.color = delugeCream
        for title in [chrome.routingTitle, chrome.clockTitle, chrome.monitoringTitle] {
            title.attributedStringValue = NSAttributedString(string: title.stringValue, attributes: [
                .font: delugeFont(10, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent(0.6), .kern: 1.4])
        }
        for label in [chrome.mainMixLabel, chrome.monitorLabel] { label.font = delugeFont(13, weight: .semibold); label.textColor = delugeCream }
        for caption in [chrome.connection, chrome.mainMixCaption, chrome.monitorCaption, chrome.songCaption, chrome.diagnostics, chrome.pageCaption] {
            caption.font = delugeFont(10, weight: .regular); caption.textColor = delugeCream.withAlphaComponent(0.6)
        }
        chrome.connection.alignment = .right
        chrome.mainMixLabel.toolTip = "Main Mix on 1-2 (SETTINGS › USB AUDIO › MAIN): the post-master mix on USB 1–2. A global Deluge setting, not saved in the song."
        chrome.matrix.onPick = { [weak self] route in self?.monitorDelugeRoute(route) }
        chrome.matrix.toolTip = "Where each track goes, as the Deluge reports it. Cyan = routed, amber outline = silenced by Main Mix on 1–2, MIX = also in the Deluge's own outputs. Click a route to monitor it. Edit on the Deluge: SELECT track › USB."
        for (segment, title) in ["Stereo", "Mono"].enumerated() {
            let key = NSButton(title: title, target: self, action: #selector(delugeModeKeyClicked(_:)))
            applyDelugePad(key, fontSize: 11)
            key.tag = segment
            chrome.modeKeys.append(key)
        }
        for page in DelugePage.allCases {
            let key = NSButton(title: page.title, target: self, action: #selector(delugePageKeyClicked(_:)))
            if page == .routing { applyDelugePad(key, fontSize: 10) } else { applyDelugeRoundKey(key) }
            key.tag = page.rawValue
            key.toolTip = page.help
            chrome.pageKeys.append(key)
        }
        mono = monitorDefaults.bool(forKey: "delugeMono")
        mode.selectedSegment = mono ? 1 : 0
        let views: [NSView] = [chrome.logo, chrome.wordmark, chrome.usbLamp, chrome.midiLamp, chrome.connection, chrome.routingTitle,
                               chrome.clockTitle, chrome.monitoringTitle, chrome.mainMixLabel, chrome.mainMixOn, chrome.mainMixOff,
                               chrome.mainMixCaption, chrome.monitorLabel, chrome.monitorCaption, chrome.songCaption, chrome.matrix,
                               chrome.diagnostics, chrome.pageCaption] + chrome.modeKeys + chrome.pageKeys
        views.forEach(view.addSubview)
        showDelugeSongState()
    }

    /// The monitor index picked last time; the pads are rebuilt on every reload.
    var savedDelugeChoice: Int { monitorDefaults.object(forKey: "delugeChoice") as? Int ?? 0 }
    func rememberDelugeChoice() {
        monitorDefaults.set(selectedPair, forKey: "delugeChoice")
        monitorDefaults.set(mono, forKey: "delugeMono")
    }

    /// Eight Mono pads or four Stereo pads; a pad's tag is its index in `choices`.
    func renderDelugePads() {
        for (index, choice) in choices.enumerated() {
            let pad = NSButton(title: choice.mono ? "\(choice.index + 1)" : "\(choice.index * 2 + 1)–\(choice.index * 2 + 2)",
                               target: self, action: #selector(selectChannels(_:)))
            applyDelugePad(pad, fontSize: 13).signal = 0
            pad.setButtonType(.pushOnPushOff)
            pad.tag = index
            pad.toolTip = choice.mono ? "\(choice.name): this USB channel in both speakers" : "USB \(choice.name) as a stereo pair"
            pad.setAccessibilityLabel(choice.mono ? choice.name : "Stereo \(choice.name)")
            channelGrid.addSubview(pad); channelButtons.append(pad)
        }
    }

    /// The page shown; the footer shows on every page.
    var delugePage: DelugePage {
        get { DelugePage(rawValue: monitorDefaults.integer(forKey: "delugePage")) ?? .routing }
        set { monitorDefaults.set(newValue.rawValue, forKey: "delugePage") }
    }
    @objc func delugePageKeyClicked(_ sender: NSButton) {
        sender.state = .off
        guard let page = DelugePage(rawValue: sender.tag), delugePage != page else { return showDelugePage() }
        delugePage = page
        // The pages differ in height, so the panel is laid out again, not only shown.
        layoutDeluge()
    }
    /// Shows the selected page's controls and lights its key; audio, clock and MIDI keep running on either page.
    func showDelugePage() {
        guard let chrome = delugeChrome else { return }
        let routing: [NSView] = [chrome.routingTitle, chrome.mainMixLabel, chrome.mainMixOn, chrome.mainMixOff, chrome.mainMixCaption,
                                 chrome.monitorLabel, chrome.monitorCaption, channelGrid, chrome.songCaption, chrome.clockTitle,
                                 clockToggle, bpmField, bpmStepper, bpmLabel, transportStatus, transportPlay, transportContinue,
                                 transportStop, chrome.monitoringTitle, volumeLabel, volume, playbackMark, button, startMachine,
                                 chrome.diagnostics] + chrome.modeKeys
        let page = delugePage
        routing.forEach { $0.isHidden = page != .routing }
        chrome.matrix.isHidden = page != .routing || chrome.song == nil
        delugeSynth?.isHidden = page != .synth
        delugeKit?.isHidden = page != .kit
        delugeCommands?.isHidden = page != .midi
        chrome.pageCaption.isHidden = page != .cv
        chrome.pageCaption.stringValue = "\(page.help). SYNTH, KIT and MIDI work now."
        chrome.pageKeys.forEach { setOctaLit($0, $0.tag == page.rawValue) }
    }

    @objc func delugeModeKeyClicked(_ sender: NSButton) {
        guard mode.selectedSegment != sender.tag else { return updateDelugeModeKeys() }
        mode.selectedSegment = sender.tag
        modeChanged()
        updateDelugeModeKeys()
    }
    func updateDelugeModeKeys() { delugeChrome?.modeKeys.forEach { setOctaLit($0, $0.tag == mode.selectedSegment) } }

    /// A click on a routed matrix cell monitors exactly that route, switching Stereo / Mono to match.
    func monitorDelugeRoute(_ route: DelugeRoute) {
        if mode.selectedSegment != (route.stereo ? 0 : 1) { mode.selectedSegment = route.stereo ? 0 : 1; modeChanged(); updateDelugeModeKeys() }
        let index = route.stereo ? route.channel / 2 : route.channel
        guard let choice = choices.firstIndex(where: { $0.index == index && $0.mono == !route.stereo }) else {
            status.stringValue = "USB \(route.channel + 1) is not available: connect the Deluge, then Refresh."; return
        }
        select(choice: choice)
    }

    /// Zero-based USB channels the current selection plays.
    var delugeMonitoredChannels: [Int] {
        guard choices.indices.contains(selectedPair) else { return [] }
        let choice = choices[selectedPair]
        return choice.mono ? [choice.index] : [choice.index * 2, choice.index * 2 + 1]
    }

    /// Applies a new song-link state: track matrix, Main Mix lamps and the song caption.
    func delugeSongChanged(_ state: DelugeSongLink.State) {
        guard let chrome = delugeChrome, state != .waiting || chrome.song == nil else { return }
        chrome.state = state
        showDelugeSongState()
        layoutCompact()
    }

    func showDelugeSongState() {
        guard let chrome = delugeChrome else { return }
        let readout = delugeMainMixReadout(chrome.state)
        chrome.mainMixOn.lit = readout.on == true; chrome.mainMixOff.lit = readout.on == false
        chrome.mainMixOn.color = readout.on == nil ? nil : delugeLED; chrome.mainMixOff.color = readout.on == nil ? nil : delugeCream
        chrome.mainMixCaption.stringValue = readout.caption
        chrome.matrix.tracks = chrome.song?.tracks ?? []
        chrome.matrix.mainMixOnUsb = chrome.song?.mainMix ?? false
        chrome.matrix.isHidden = chrome.song == nil || delugePage != .routing
        chrome.midiLamp.lit = chrome.state != .disconnected
        switch chrome.state {
        case .ready(let song):
            let routed = song.tracks.filter { !delugeRoutes(usb: $0.usb, mainMix: song.mainMix).isEmpty }.count
            chrome.songCaption.stringValue = "Song \(song.name.isEmpty ? "(not saved yet)" : song.name) · \(routed) of \(song.tracks.count) tracks on USB · "
                + "edit on the Deluge: SELECT track › USB, or SETTINGS › USB AUDIO › ROUT / AUTO / MODE / RSET."
            chrome.songCaption.toolTip = song.dir.isEmpty ? nil : "\(song.dir)/\(song.name)"
        case .unsupported:
            chrome.songCaption.stringValue = "Track routing: this firmware answers MIDI but does not report its song, so no tracks are shown. "
                + "Flash the usb-song-report build to see them. Route tracks on the Deluge: SELECT track › USB."
        case .waiting:
            chrome.songCaption.stringValue = "Track routing: asking the Deluge for its song…"
        case .disconnected:
            chrome.songCaption.stringValue = "Track routing: Deluge MIDI not found."
        }
    }

    /// 20 Hz: pad signal LEDs, header lamps, the monitored ring in the matrix and the diagnosis line.
    func updateDelugeSignals() {
        guard let chrome = delugeChrome else { return }
        let streaming = lane?.isStreaming == true
        let peaks = lane?.meterPeaks() ?? []
        for pad in channelButtons {
            guard let cell = pad.cell as? DelugePadCell, choices.indices.contains(pad.tag) else { continue }
            let choice = choices[pad.tag]
            let channels = choice.mono ? [choice.index] : [choice.index * 2, choice.index * 2 + 1]
            let peak = channels.filter(peaks.indices.contains).map { peaks[$0] }.max() ?? 0
            let level: Float = peak > delugeSilence ? max(0.15, min(1, (20 * log10(peak) + 60) / 60)) : 0
            if abs((cell.signal ?? 0) - level) > 0.04 || (level == 0) != ((cell.signal ?? 0) == 0) { cell.signal = level; pad.needsDisplay = true }
        }
        chrome.usbLamp.lit = selectedDevice != nil
        chrome.connection.stringValue = selectedDevice == nil ? "USB audio not connected"
            : "\(channelCount) USB in · \(streaming ? "streaming" : "input closed")"
        chrome.matrix.monitored = Set(delugeMonitoredChannels)
        let now = Date.timeIntervalSinceReferenceDate
        if now - chrome.outputCheckedAt > 1 { chrome.output = macDefaultOutput(); chrome.outputCheckedAt = now }
        let diagnosis = delugeDiagnosis(deviceFound: selectedDevice != nil, cueOpen: lane != nil, streaming: streaming, peaks: peaks,
                                        selected: delugeMonitoredChannels, volume: volume.doubleValue, output: chrome.output)
        if chrome.diagnostics.stringValue != diagnosis.text {
            chrome.diagnostics.stringValue = diagnosis.text
            chrome.diagnostics.textColor = diagnosis.problem ? delugeAmber : delugeCream.withAlphaComponent(0.75)
        }
    }

    /// Places every control, measured down from the top; the panel grows with the song's track count.
    func layoutDeluge() {
        guard let chrome = delugeChrome else { return }
        let width: CGFloat = 560, margin: CGFloat = 20, right = width - margin, inner = right - margin
        let matrixHeight = chrome.song.map { DelugeMatrixMetrics.height(rows: $0.tracks.count) } ?? 0
        let below = 238 + (matrixHeight > 0 ? matrixHeight + 8 : 0)
        let clockEnd = below + 104, monitorEnd = clockEnd + 96
        let synthEnd = 68 + DelugeSynthPage.height + 12
        let kitEnd = 56 + DelugeKitSection.height + 12, captionEnd: CGFloat = 56 + 64
        let commandsEnd = 68 + DelugeCommandsSection.height + 12
        let page = delugePage
        let footerTop: CGFloat = switch page {
        case .routing: monitorEnd
        case .synth: synthEnd
        case .kit: kitEnd
        case .midi: commandsEnd
        case .cv: captionEnd
        }
        let height = footerTop + 64
        func box(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { panelRect(x, top, w, h, panelHeight: height) }
        octaBackground.frame = NSRect(x: 0, y: 0, width: width, height: height)
        titleLabel.isHidden = true; channelLabel.isHidden = true; mode.isHidden = true

        chrome.logo.cell = 3
        chrome.logo.frame = box(margin, 13, chrome.logo.intrinsicContentSize.width, chrome.logo.intrinsicContentSize.height)
        chrome.wordmark.frame = box(margin + 44, 10, 110, 32)
        chrome.usbLamp.frame = box(right - 136, 12, 80, 16)
        chrome.midiLamp.frame = box(right - 52, 12, 52, 16)
        chrome.connection.frame = box(right - 136, 31, 136, 14)
        for key in chrome.pageKeys {
            key.frame = key.tag == DelugePage.routing.rawValue ? box(166, 12, 74, 32) : box(214 + CGFloat(key.tag) * 36, 10, 36, 36)
        }
        chrome.pageCaption.frame = box(margin, 72, inner, 30)

        chrome.routingTitle.frame = box(margin, 62, 200, 14)
        chrome.mainMixLabel.frame = box(margin, 84, 84, 18)
        chrome.mainMixOn.frame = box(112, 85, 44, 16)
        chrome.mainMixOff.frame = box(160, 85, 50, 16)
        chrome.mainMixCaption.frame = box(218, 80, right - 218, 28)
        chrome.monitorLabel.frame = box(margin, 120, 84, 18)
        for (index, key) in chrome.modeKeys.enumerated() { key.frame = box(108 + CGFloat(index) * 70, 114, 66, 30) }
        chrome.monitorCaption.frame = box(254, 117, right - 254, 28)
        channelGrid.frame = box(margin, 152, inner, 42)
        let columns = CGFloat(max(1, channelButtons.count)), gap: CGFloat = 6
        let padWidth = ((inner - gap * (columns - 1)) / columns).rounded(.down)
        for (index, pad) in channelButtons.enumerated() { pad.frame = NSRect(x: CGFloat(index) * (padWidth + gap), y: 0, width: padWidth, height: 42) }
        chrome.songCaption.frame = box(margin, 202, inner, 30)
        chrome.matrix.frame = box(margin, 238, inner, matrixHeight)

        chrome.clockTitle.frame = box(margin, below + 12, 200, 14)
        clockToggle.frame = box(margin, below + 34, 120, 26)
        bpmField.font = delugeFont(14, weight: .semibold)
        bpmField.frame = box(146, below + 35, 56, 24)
        bpmStepper.frame = box(204, below + 33, 19, 28)
        bpmLabel.font = delugeFont(10); bpmLabel.textColor = delugeCream.withAlphaComponent(0.6)
        bpmLabel.frame = box(228, below + 39, 32, 16)
        transportStatus.font = delugeFont(10, weight: .regular); transportStatus.textColor = delugeCream.withAlphaComponent(0.6)
        transportStatus.frame = box(margin, below + 66, 290, 30)
        for (index, key) in [transportPlay, transportContinue, transportStop].enumerated() {
            key.frame = box(right - 252 + CGFloat(index) * 86, below + 30, 80, 58)
        }

        chrome.monitoringTitle.frame = box(margin, clockEnd + 12, 200, 14)
        volumeLabel.font = delugeFont(12, weight: .semibold); volumeLabel.textColor = delugeCream
        volumeLabel.frame = box(margin, clockEnd + 38, 56, 18)
        volume.frame = box(76, clockEnd + 35, 150, 24)
        playbackMark.frame = box(232, clockEnd + 37, 26, 20)
        button.frame = box(264, clockEnd + 30, 80, 34)
        startMachine.frame = box(356, clockEnd + 34, 120, 26)
        chrome.diagnostics.frame = box(margin, clockEnd + 66, inner, 28)
        delugeSynth?.frame = box(margin, 68, inner, DelugeSynthPage.height)
        delugeKit?.frame = box(margin, 68, inner, DelugeKitSection.height)
        delugeCommands?.frame = box(margin, 68, inner, DelugeCommandsSection.height)

        for (index, item) in hardwareFooter.enumerated() {
            switch index {
            case 0, 1: item.frame = box(margin + CGFloat(index) * 92, footerTop + 12, 86, 30)
            default:
                guard let note = item as? NSTextField else { continue }
                note.font = delugeFont(10, weight: .regular); note.textColor = delugeCream.withAlphaComponent(0.45); note.alignment = .right
                note.frame = box(right - 260, footerTop + 44, 260, 14)
            }
        }
        status.font = delugeFont(10, weight: .regular); status.textColor = delugeCream.withAlphaComponent(0.6)
        status.frame = box(208, footerTop + 10, right - 208, 30)
        let dividers: [CGFloat] = switch page {
        case .routing: [56, below, clockEnd, monitorEnd]
        case .synth: [56, synthEnd]
        case .kit, .midi, .cv: [56, footerTop]
        }
        octaBackground.dividers = dividers.map { box(margin, $0, inner, 1) }
        updateDelugeModeKeys()
        showDelugePage()
        let size = NSSize(width: width, height: height)
        container?.setFrameSize(size); sizeChanged?(size)
    }
}
