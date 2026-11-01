import Cocoa

/// What the mixer needs from the panel that owns it: the Rytm audio lane for the Mac mix and meters, and a device reload.
protocol RytmMixerHost: AnyObject {
    var lane: AudioLane? { get }
    /// USB audio channels of the open Rytm device (12 = stems, 2 = Main Out only, 0 = none).
    var channelCount: Int { get }
    func reload()
}

/// Rytm mixer geometry. Everything else is computed from the view's size, so the same view fills the 720 pt panel or a
/// resizable window.
enum RytmMixerMetrics {
    /// Height inside the RYTM panel (unchanged from the routing-box layout, so the popover keeps its size).
    static let height: CGFloat = 484
    static let headerHeight: CGFloat = 32, captionTop: CGFloat = 42, stripsTop: CGFloat = 60, footerHeight: CGFloat = 44
    static let stripGap: CGFloat = 4, groupGap: CGFloat = 18
    static let minimumWindowSize = NSSize(width: 720, height: 460)
    /// Strip frames (flipped, from the strips area's top-left): `count − 1` equal strips, then the last one (MAIN or FX)
    /// set apart by `groupGap`, `lastScale` × as wide. Strips stop growing at `maxWidth`; the row is then centred.
    static func stripFrames(count: Int, width: CGFloat, height: CGFloat, lastScale: CGFloat, maxWidth: CGFloat) -> [NSRect] {
        guard count > 1 else { return [] }
        let regular = CGFloat(count - 1)
        let fitted = (width - (regular - 1) * stripGap - groupGap) / (regular + lastScale)
        let strip = min(maxWidth, max(30, fitted.rounded(.down)))
        let used = regular * strip + (regular - 1) * stripGap + groupGap + lastScale * strip
        var x = max(0, ((width - used) / 2).rounded(.down))
        var frames: [NSRect] = []
        for index in 0..<count {
            let last = index == count - 1
            if last { x += groupGap - stripGap }
            let stripWidth = last ? (lastScale * strip).rounded(.down) : strip
            frames.append(NSRect(x: x, y: 0, width: stripWidth, height: height)); x += stripWidth + stripGap
        }
        return frames
    }
}

private final class RytmMixerRootView: NSView {
    var onResize: (() -> Void)?
    override var isFlipped: Bool { true }
    override func resizeSubviews(withOldSize oldSize: NSSize) { onResize?() }
}

/// Rounded backing plates behind the strip groups (voices / tracks, MAIN / FX).
private final class RytmMixerBacking: NSView {
    var groups: [NSRect] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        for group in groups {
            let plate = NSBezierPath(roundedRect: group.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
            NSColor(white: 0, alpha: 0.22).setFill(); plate.fill()
            NSColor(white: 1, alpha: 0.06).setStroke(); plate.stroke()
        }
    }
}

/// The MIXER view of the Rytm panel: Computer mode mixes the USB stems for Mac monitoring, Machine mode edits the Rytm's
/// kit levels, mutes, MIDI channels and global routing. Lives as long as the panel, so its mix survives view switches,
/// and can move into its own resizable window (WINDOW) and back.
final class RytmMixerPanel: NSObject, NSWindowDelegate {
    weak var owner: RytmMixerHost?
    let link: RytmMixerLink
    let view: NSView
    /// Source of truth for the two radio pairs; the keys only show and set them.
    let mode = NSSegmentedControl(labels: ["Computer", "Machine"], trackingMode: .selectOne, target: nil, action: nil)
    let sourceMode = NSSegmentedControl(labels: ["Stems", "Main Out"], trackingMode: .selectOne, target: nil, action: nil)
    let status = NSTextField(wrappingLabelWithString: "")
    /// The mixer moved into or out of its window.
    var detachChanged: (() -> Void)?
    private var modeKeys: [NSButton] = [], sourceKeys: [NSButton] = []
    private var windowKey: NSButton!, refreshKey: NSButton!
    private let groupCaptions = [NSTextField(labelWithString: ""), NSTextField(labelWithString: "")]
    private let backing = RytmMixerBacking()
    private(set) var strips: [MixerStrip] = []
    var routeButtons: [NSButton] { strips.flatMap(\.routeKeys) }
    var localLevels = [Int](repeating: 100, count: 9)
    var localMute = [Bool](repeating: false, count: 9)
    var localSolo = [Bool](repeating: false, count: 9)
    var localRoute = [Bool](repeating: true, count: 8)
    /// Meter refresh while the view is on screen, paced by the performance mode.
    var meterTicker: RytmUITicker?
    private var window: NSWindow?
    var isDetached: Bool { window != nil }
    var machine: Bool { mode.selectedSegment == 1 }

    init(owner: RytmMixerHost, link: RytmMixerLink) {
        self.owner = owner; self.link = link
        let root = RytmMixerRootView(frame: NSRect(x: 0, y: 0, width: OctaMetrics.width, height: RytmMixerMetrics.height))
        view = root
        super.init()
        mode.selectedSegment = 0; sourceMode.selectedSegment = 0
        for (index, title) in ["COMPUTER", "MACHINE"].enumerated() { modeKeys.append(key(title, #selector(modeKeyClicked(_:)), tag: index)) }
        for (index, title) in ["STEMS", "MAIN OUT"].enumerated() { sourceKeys.append(key(title, #selector(sourceKeyClicked(_:)), tag: index)) }
        modeKeys[0].toolTip = "Computer: mix the Rytm's USB stems for listening on this Mac. Nothing is sent to the Rytm."
        modeKeys[1].toolTip = "Machine: the Rytm's own kit levels, mutes, solos, MIDI channels and global routing, read from and written to the machine."
        sourceKeys[0].toolTip = "Stems: the eight dry voice groups on USB 3–10."
        sourceKeys[1].toolTip = "Main Out: the Rytm's complete stereo mix on USB 1–2, including its FX."
        windowKey = key("WINDOW", #selector(windowClicked))
        windowKey.toolTip = "Open the mixer in its own resizable window; close the window to bring it back here."
        refreshKey = key("REFRESH", #selector(refreshClicked))
        refreshKey.toolTip = "Machine: read levels, mutes, channels and routing again. Computer: re-open the Rytm audio device."
        status.font = octaFont(10); status.textColor = .secondaryLabelColor; status.maximumNumberOfLines = 2
        for caption in groupCaptions { caption.font = octaFont(10); caption.textColor = .secondaryLabelColor; caption.lineBreakMode = .byTruncatingTail }
        ([backing] + groupCaptions + modeKeys + sourceKeys + [windowKey, refreshKey, status] as [NSView]).forEach(view.addSubview)
        root.onResize = { [weak self] in self?.layout() }
        rebuild()
    }
    deinit { window?.delegate = nil; window?.close() }

    private func key(_ title: String, _ action: Selector, tag: Int = 0) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.tag = tag
        let cell = OctaKeyCell(); cell.fontSize = 10; cell.lightColor = rytmWhite
        applyOctaCell(button, cell); button.setButtonType(.momentaryPushIn)
        return button
    }

    // MARK: Lifecycle

    /// Called by the owning panel whenever the shared link learns something new from the Rytm.
    func linkChanged() { guard machine else { return }; refreshValues(); refreshRoutes() }
    /// The view became visible: read the machine (Machine mode) or re-apply the Mac mix, and run the meters.
    func activate() {
        if machine { link.pollKit = true; link.refresh() }
        else { applyComputerMix() }
        meterTicker = RytmUIClock.shared.add(.meter, view: view, polls: true) { [weak self] in self?.updateMeters() }
    }
    /// The view was hidden: stop the meters and kit polling (the window keeps them running). The Computer mix stays applied.
    func deactivate() { guard !isDetached else { return }; meterTicker = nil; link.pollKit = false }

    // MARK: Window

    @objc func windowClicked() { if let window { window.performClose(nil) } else { detach() } }
    /// Brings the mixer window to the front (the MIXER key while the mixer is detached).
    func showWindow() { window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    private func detach() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Analog Rytm MKII · Mixer"
        window.appearance = RytmFinish.current.appearance
        window.isReleasedWhenClosed = false
        window.contentMinSize = RytmMixerMetrics.minimumWindowSize
        window.delegate = self
        let background = OctaPanelView(frame: window.contentLayoutRect)
        background.paint(RytmFinish.current)
        window.contentView = background
        if !window.setFrameUsingName("RytmMixerWindow") { window.center() }
        window.setFrameAutosaveName("RytmMixerWindow")
        view.removeFromSuperview(); view.isHidden = false
        view.frame = background.bounds.insetBy(dx: 0, dy: 10); view.autoresizingMask = [.width, .height]
        background.addSubview(view)
        self.window = window
        showWindow(); activate()
        detachChanged?(); updateHeaderKeys()
    }
    /// Repaints the detached window in `finish`; in the panel the mixer follows the panel by itself.
    func applyFinish(_ finish: RytmFinish) {
        guard let window else { return }
        window.appearance = finish.appearance
        (window.contentView as? OctaPanelView)?.paint(finish)
        window.contentView.map(redrawSubtree)
    }
    func windowWillClose(_ notification: Notification) {
        view.removeFromSuperview(); view.autoresizingMask = []
        window?.delegate = nil; window = nil
        detachChanged?(); updateHeaderKeys()
    }

    // MARK: Modes

    @objc private func modeKeyClicked(_ sender: NSButton) {
        guard mode.selectedSegment != sender.tag else { updateHeaderKeys(); return }
        mode.selectedSegment = sender.tag; modeChanged()
    }
    @objc private func sourceKeyClicked(_ sender: NSButton) {
        guard sourceMode.isEnabled, sourceMode.selectedSegment != sender.tag else { updateHeaderKeys(); return }
        sourceMode.selectedSegment = sender.tag; sourceChanged()
    }
    func modeChanged() {
        // No MIDI writes on a mode switch: machine values are read from hardware.
        if machine { owner?.lane?.setCustomMix(nil); link.pollKit = true; link.refresh() }
        else { link.pollKit = false }
        rebuild(); applyComputerMix()
    }
    func sourceChanged() { refreshValues(); applyComputerMix() }
    @objc func refreshClicked() {
        owner?.reload()
        if machine { link.refresh() } else { refreshValues(); applyComputerMix() }
    }
    private func updateHeaderKeys() {
        for key in modeKeys + sourceKeys + [windowKey!, refreshKey!] where key.state != .off { key.state = .off }
        for key in modeKeys { setOctaLit(key, key.tag == mode.selectedSegment) }
        for key in sourceKeys { setOctaLit(key, key.tag == sourceMode.selectedSegment); key.isHidden = machine; key.isEnabled = sourceMode.isEnabled }
        setOctaLit(windowKey!, isDetached)
    }

    // MARK: Strips

    func rebuild() {
        strips.forEach { $0.removeFromSuperview() }; strips.removeAll()
        if machine {
            for index in 0..<13 {
                let fx = index == 12
                let parts = rytmTrackNames[index].components(separatedBy: " ")
                strips.append(MixerStrip(name: parts[0], sourceText: fx ? "FX" : "TRK \(index + 1)", index: index, controller: self,
                                         routes: fx ? [] : ["MAIN", "FX"], mutable: !fx, soloable: !fx, stereo: fx, showsChannel: true))
            }
        } else {
            for index in 0..<9 {
                let main = index == 8
                strips.append(MixerStrip(name: main ? "MAIN" : rytmVoiceNames[index], sourceText: main ? "USB 1-2" : "USB \(index + 3)", index: index,
                                         controller: self, routes: main ? [] : ["MAC"], mutable: true, soloable: !main, stereo: main, showsChannel: false))
            }
        }
        for strip in strips {
            for key in strip.routeKeys {
                let row = key.tag / 16, name = machine ? rytmTrackNames[strip.index] : rytmVoiceNames[strip.index]
                key.toolTip = machine ? "\(name) → Rytm \(row == 0 ? "MAIN outputs" : "FX sends") (global routing; a kit using its own routing may override it)."
                                      : "\(name) in this Mac mix (Stems). Off removes it from the Mac mix only."
            }
            view.addSubview(strip)
        }
        groupCaptions[0].stringValue = octaPixelText(machine ? "TRACKS 1–12 · KIT LEVEL · MUTE · SOLO · GLOBAL MAIN / FX ROUTING" : "VOICES · USB STEMS · MAC MONITORING ONLY")
        groupCaptions[1].stringValue = octaPixelText(machine ? "FX" : "MAIN")
        status.stringValue = machine ? "Reading current levels, MIDI channels and routing…" : "Stems: individual dry voices. Main Out: the Rytm's complete stereo mix, including its FX."
        layout(); refreshValues(); refreshRoutes()
    }
    /// Places header, group captions, strips and footer for the view's current size.
    func layout() {
        let m = RytmMixerMetrics.self, margin = OctaMetrics.margin
        let width = view.bounds.width, height = view.bounds.height, inner = width - 2 * margin
        modeKeys[0].frame = NSRect(x: margin, y: 0, width: 104, height: m.headerHeight)
        modeKeys[1].frame = NSRect(x: margin + 108, y: 0, width: 96, height: m.headerHeight)
        sourceKeys[0].frame = NSRect(x: margin + 226, y: 0, width: 82, height: m.headerHeight)
        sourceKeys[1].frame = NSRect(x: margin + 312, y: 0, width: 96, height: m.headerHeight)
        windowKey.frame = NSRect(x: width - margin - 92, y: 0, width: 92, height: m.headerHeight)
        let stripsHeight = height - m.stripsTop - m.footerHeight
        let frames = machine
            ? m.stripFrames(count: 13, width: inner, height: stripsHeight, lastScale: 1.25, maxWidth: 76)
            : m.stripFrames(count: 9, width: inner, height: stripsHeight, lastScale: 1.9, maxWidth: 96)
        for (strip, frame) in zip(strips, frames) { strip.frame = frame.offsetBy(dx: margin, dy: m.stripsTop); strip.layoutStrip() }
        if let first = frames.first, let lastRegular = frames.dropLast().last, let last = frames.last {
            let voices = NSRect(x: first.minX - 6, y: -22, width: lastRegular.maxX - first.minX + 12, height: stripsHeight + 28)
            let master = NSRect(x: last.minX - 6, y: -22, width: last.width + 12, height: stripsHeight + 28)
            backing.frame = NSRect(x: margin, y: m.stripsTop, width: inner, height: stripsHeight).insetBy(dx: -8, dy: -26)
            backing.groups = [voices, master].map { $0.offsetBy(dx: 8, dy: 26) }
            groupCaptions[0].frame = NSRect(x: margin + voices.minX + 6, y: m.captionTop, width: voices.width - 12, height: 14)
            groupCaptions[1].frame = NSRect(x: margin + master.minX + 6, y: m.captionTop, width: master.width - 12, height: 14)
        }
        let footerTop = height - m.footerHeight + 8
        refreshKey.frame = NSRect(x: width - margin - 100, y: footerTop, width: 100, height: 32)
        status.frame = NSRect(x: margin, y: footerTop, width: inner - 112, height: 32)
        updateHeaderKeys()
    }
    func refreshValues() {
        if !machine, owner?.channelCount == 2 { sourceMode.selectedSegment = 1; sourceMode.isEnabled = false }
        else { sourceMode.isEnabled = true }
        let mainOnly = sourceMode.selectedSegment == 1
        for strip in strips {
            let index = strip.index
            if machine {
                let valid = link.globalReady && link.kitReady && link.ccReceive && link.channels[index] < 16
                strip.update(level: link.levels[index], muted: index < 12 ? link.muted[index] : false, soloed: index < 12 ? link.solo[index] : false, enabled: valid, midiChannel: link.channels[index])
                strip.channel.isEnabled = link.globalReady
            } else {
                let count = owner?.channelCount ?? 0
                let available = index == 8 ? count >= 2 : (count == 10 || count == 12)
                strip.update(level: localLevels[index], muted: localMute[index], soloed: localSolo[index], enabled: available && (mainOnly ? index == 8 : index < 8))
            }
        }
        if machine, link.globalReady, link.kitReady, link.settingsReady, status.stringValue.hasPrefix("Reading") {
            status.stringValue = "Connected to Rytm. Select a MIDI channel under any track marked OFF to enable its controls."
        }
        if machine, link.globalReady, !link.ccReceive { status.stringValue = "Rytm: enable MIDI CONFIG → PORT CONFIG → RECEIVE CC/NRPN to edit levels." }
        updateHeaderKeys()
    }

    // MARK: Actions

    @objc func channelChanged(_ sender: NSPopUpButton) {
        guard machine else { return }
        link.setChannel(sender.tag, value: sender.indexOfSelectedItem == 0 ? 255 : UInt8(sender.indexOfSelectedItem - 1))
    }
    func levelChanged(_ index: Int, _ value: Int) {
        if machine { link.setLevel(index, value: value) }
        else { localLevels[index] = value; applyComputerMix() }
        strips.first { $0.index == index }?.value.stringValue = "\(value)"
    }
    @objc func muteChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if machine { link.setMute(sender.tag, enabled: on); link.changed?() }
        else { localMute[sender.tag] = on; applyComputerMix() }
        refreshValues()
    }
    @objc func soloChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if machine { link.setSolo(sender.tag, enabled: on) }
        else { localSolo[sender.tag] = on; applyComputerMix() }
        refreshValues()
    }
    func applyComputerMix() {
        guard !machine, let lane = owner?.lane else { return }
        let weights: [(Int, Float, Float)]
        if sourceMode.selectedSegment == 1 {
            let gain = localMute[8] ? Float(0) : Float(localLevels[8]) / 100
            weights = [(0, gain, 0), (1, 0, gain)]
        } else {
            let hasSolo = localSolo.prefix(8).contains(true)
            weights = (0..<8).map { index in
                let audible = !localMute[index] && localRoute[index] && (!hasSolo || localSolo[index])
                let gain = audible ? Float(localLevels[index]) / 100 * 0.70710678 : 0
                return (index + 2, gain, gain)
            }
        }
        lane.setCustomMix(weights)
    }
    /// Routing keys: Machine = the Rytm's global MAIN / FX masks, Computer = MAC (voice in this Mac mix, Stems only).
    func refreshRoutes() {
        let mainOnly = sourceMode.selectedSegment == 1
        for button in routeButtons {
            let main = button.tag < 16, index = button.tag % 16
            let enabled = machine ? link.globalReady : main && !mainOnly
            let on = machine ? ((main ? link.mainMask : link.fxMask) & (1 << index) != 0) : (main && localRoute[index])
            button.isEnabled = enabled; button.state = on ? .on : .off
        }
    }
    @objc func routeClicked(_ sender: NSButton) {
        let main = sender.tag < 16, index = sender.tag % 16, on = sender.state == .on
        if machine { link.setRoute(main: main, track: index, enabled: on) }
        else if main { localRoute[index] = on; applyComputerMix() }
        if !machine { refreshRoutes() }
    }
    func updateMeters() {
        let peaks = owner?.lane?.meterPeaks() ?? []
        let physicalChannels = machine ? [2, 3, 4, 4, 5, 6, 7, 7, 8, 8, 9, 9, -1] : Array(2...9) + [-2]
        func shown(_ peak: Float) -> Double { Double(min(1, sqrt(max(0, peak)))) }
        for strip in strips {
            let channel = physicalChannels[strip.index]
            // The FX track has no USB stem of its own: its meter stays dark rather than borrowing another signal.
            if channel == -1 { strip.meter.levels = [0, 0]; continue }
            if channel == -2 {
                var left = peaks.count >= 2 ? peaks[0] : 0, right = peaks.count >= 2 ? peaks[1] : 0
                if !machine { let gain = localMute[8] ? 0 : Float(localLevels[8]) / 100; left *= gain; right *= gain }
                strip.meter.levels = [shown(left), shown(right)]
                continue
            }
            var level: Float = channel < peaks.count ? peaks[channel] : 0
            if !machine { level *= Float(localLevels[strip.index]) / 100; if localMute[strip.index] { level = 0 } }
            strip.meter.levels = [shown(level)]
        }
    }
}
