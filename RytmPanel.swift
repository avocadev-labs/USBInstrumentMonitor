import Cocoa

/// Analog Rytm panel geometry, in points.
enum RytmMetrics {
    static let pad: CGFloat = 88
    static let caption: CGFloat = 20
    static let pitchX: CGFloat = 104
    static let pitchY: CGFloat = 112
    static let gridHeight: CGFloat = 2 * pitchY + pad + caption
    /// Left edge of the Monitor column inside the pad grid view.
    static let monitorX: CGFloat = 448
    /// The virtual screen at the bottom of the Monitor column.
    static let displayHeight: CGFloat = 156
}

/// Short voice name of a track's pad: "BD" … "CB".
func rytmPadName(_ track: Int) -> String { rytmTrackNames[track].components(separatedBy: " ").first ?? "" }

/// Pad frames (caption included) in the Rytm's 4 × 3 order: BD SD RS CP bottom row, BT LT MT HT middle, CH OH CY CB top.
/// - Returns: twelve frames indexed by track, in the pad grid view's bottom-left coordinates.
func rytmPadLayout() -> [NSRect] {
    (0..<12).map { track in
        NSRect(x: CGFloat(track % 4) * RytmMetrics.pitchX, y: CGFloat(track / 4) * RytmMetrics.pitchY,
               width: RytmMetrics.pad, height: RytmMetrics.pad + RytmMetrics.caption)
    }
}

/// Tracks whose pad shares a voice with the pad to its right (RS/CP, MT/HT, CH/OH, CY/CB); the machine prints "||" between them.
let rytmPairedTracks = [2, 6, 8, 10]

/// The "||" mark in the gap right of each paired pad, centred on the pad face.
/// - Returns: one frame per `rytmPairedTracks` entry, in the pad grid view's coordinates.
func rytmPairMarkLayout() -> [NSRect] {
    let pads = rytmPadLayout(), gap = RytmMetrics.pitchX - RytmMetrics.pad
    return rytmPairedTracks.map { track in
        NSRect(x: pads[track].maxX, y: pads[track].minY + RytmMetrics.caption + RytmMetrics.pad / 2 - 12, width: gap, height: 24)
    }
}

/// Two short grey bars, as printed between paired pads on the machine.
final class RytmPairMark: NSView {
    override func draw(_ dirtyRect: NSRect) {
        RytmFinish.current.inkSoft.setFill()
        for x in [bounds.midX - 4, bounds.midX + 1] { NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: 3, height: bounds.height), xRadius: 1, yRadius: 1).fill() }
    }
}

/// One Rytm MKII pad: the pack's blank pad sprite (idle, pressed while the mouse holds it), lit green while the track is
/// unmuted with the panel's own LED light, a white flash when the track plays, a ring on the voice CUE monitors, and the
/// coloured LED light of the power-on sequence (`showBoot`). BLACK tones the light grey sprite down to the black machine's rubber.
final class RytmPad: NSView {
    let track: Int
    /// Plain click on the pad face: the current mode's action (play, mute, …); never changes the editing track.
    var onPress: (() -> Void)?
    /// Shift-click, or a click on the track label: make this the editing track.
    var onSelect: (() -> Void)?
    /// Option- or right-click: pick this voice for CUE.
    var onMonitor: (() -> Void)?
    /// Mouse up after a plain click (PERF pads light only while held).
    var onRelease: (() -> Void)?
    /// Scroll over the pad; returns false to pass the event on (only CHRO uses it).
    var onScroll: ((NSEvent) -> Bool)?
    /// The last mouse down was a plain press, so its mouse up releases the pad.
    private var pressing = false
    /// The blank pad sprites; nil when the pack is not bundled (the pad is then a plain rounded face in the finish's colours).
    private static let art = RytmButtonArt.named("pad_01")
    /// The rubber: the idle or pressed sprite on its canvas, or the plain face.
    private let body = CALayer()
    /// Black over the sprite, by the finish's `tone`.
    private let tone = CALayer()
    /// LED shining up through the translucent rubber: colour over the face, hot centre fading to a saturated edge.
    private let ledFill = CALayer(), ledCore = CAGradientLayer()
    private let light = CALayer(), glow = CAGradientLayer()
    private let bootLight = CALayer(), bootCore = CAGradientLayer(), unpowered = CALayer()
    /// Outline of the CUE-monitored / inspected pad.
    private let ringLayer = CALayer()
    /// Pending switch-off of a plain (ECO) flash.
    private var flashOff: DispatchWorkItem?
    static let look = HardwarePadLook.standard
    static var plainFlashSeconds: Double { look.plainFlashSeconds }
    private let caption = NSTextField(labelWithString: "")
    /// Last LED state and label, so a finish change can repaint the rubber under them.
    private var led: RytmPadLED?, ring = false, selected = false
    /// Label under the pad when no mode overrides it: track number and name.
    private let trackLabel: String
    init(track: Int, name: String) {
        self.track = track
        trackLabel = panelPixelText("\(track + 1) \(name)")
        let size = RytmMetrics.pad
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size + RytmMetrics.caption))
        wantsLayer = true
        let look = Self.look
        // The sprite's body spans the pad width; its height follows the sprite (212 : 204, never stretched), centred in the square.
        let bodyWidth = size - 2 * look.bodyInset, bodyHeight = RytmButtonArt.bodyHeight(forWidth: bodyWidth)
        let padRect = CGRect(x: look.bodyInset, y: RytmMetrics.caption + look.bodyInset + (bodyWidth - bodyHeight) / 2, width: bodyWidth, height: bodyHeight)
        let radius = RytmButtonArt.cornerRadius(forWidth: bodyWidth)
        if let art = Self.art {
            body.frame = RytmButtonArt.canvasFrame(body: padRect); body.contents = art.idle; body.contentsGravity = .resize
        } else {
            body.frame = padRect; body.cornerRadius = radius; body.borderWidth = 1
        }
        tone.frame = padRect; tone.cornerRadius = radius; tone.backgroundColor = NSColor.black.cgColor
        let face = Self.art == nil ? padRect.insetBy(dx: look.plainFaceInset, dy: look.plainFaceInset) : RytmButtonArt.faceFrame(body: padRect)
        let faceRadius = RytmButtonArt.padFaceRadius * bodyWidth / RytmButtonArt.body.width
        ledFill.frame = face; ledFill.cornerRadius = faceRadius
        // Halo: light escaping around the pad onto the panel.
        ledFill.shadowRadius = look.ledHaloRadius; ledFill.shadowOffset = .zero
        ledFill.shadowPath = CGPath(roundedRect: padRect.offsetBy(dx: -face.minX, dy: -face.minY), cornerWidth: radius, cornerHeight: radius, transform: nil)
        ledCore.type = .radial; ledCore.frame = face; ledCore.cornerRadius = faceRadius; ledCore.opacity = 0
        ledCore.startPoint = look.ledCore.start; ledCore.endPoint = look.ledCore.end
        ledCore.locations = look.ledCore.locations
        light.frame = padRect; light.opacity = 0
        light.shadowColor = rytmWhite.cgColor; light.shadowRadius = look.flashHaloRadius; light.shadowOpacity = look.flashHaloOpacity; light.shadowOffset = .zero
        light.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: padRect.size), cornerWidth: radius, cornerHeight: radius, transform: nil)
        glow.type = .radial; glow.frame = CGRect(origin: .zero, size: padRect.size); glow.cornerRadius = radius
        glow.colors = look.flashGlow.colors.map(\.cgColor)
        glow.startPoint = look.flashGlow.start; glow.endPoint = look.flashGlow.end
        light.addSublayer(glow)
        bootLight.frame = padRect; bootLight.cornerRadius = radius; bootLight.opacity = 0
        bootLight.shadowRadius = look.bootHaloRadius; bootLight.shadowOffset = .zero
        bootLight.shadowPath = light.shadowPath
        bootCore.type = .radial; bootCore.frame = CGRect(origin: .zero, size: padRect.size); bootCore.cornerRadius = radius
        bootCore.colors = look.bootCore.colors.map(\.cgColor)
        bootCore.locations = look.bootCore.locations
        bootCore.startPoint = look.bootCore.start; bootCore.endPoint = look.bootCore.end
        bootLight.addSublayer(bootCore)
        ringLayer.frame = padRect.insetBy(dx: -look.ringOutset, dy: -look.ringOutset); ringLayer.cornerRadius = radius + look.ringOutset
        // Unplugged: the rubber reads a shade darker, so "off" is visible even with every LED dark.
        unpowered.frame = padRect; unpowered.cornerRadius = radius; unpowered.backgroundColor = NSColor(white: 0, alpha: look.unpoweredAlpha).cgColor
        [body, tone, ledFill, ledCore, bootLight, light, ringLayer, unpowered].forEach { layer?.addSublayer($0) }
        caption.stringValue = trackLabel; caption.font = panelFont(look.captionFontSize)
        caption.alignment = .center; caption.frame = NSRect(x: 0, y: 0, width: size, height: look.captionHeight)
        addSubview(caption)
        applyFinish()
    }
    /// Repaints the rubber's tone, the ring and the track label in the current finish; the LED state stays as it is.
    func applyFinish() {
        let rubber = RytmFinish.current.pads
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tone.opacity = rubber.tone
        if Self.art == nil { body.backgroundColor = rubber.face.cgColor; body.borderColor = rubber.border.cgColor }
        light.shadowOpacity = rubber.flashHalo
        CATransaction.commit()
        show(led: led, ring: ring)
        showSelected(selected)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// - Parameters: muted: the Rytm's mute for this track (nil = not read yet); monitored: this voice is what CUE plays.
    func show(muted: Bool?, monitored: Bool) {
        // Like the machine in QPER/mute mode: unmuted pads glow green, muted (or unknown) pads go back to grey rubber.
        show(led: muted == false ? .green : nil, ring: monitored)
        let state = muted == nil ? "Mute state not read from the Rytm yet." : muted == true ? "Muted (pad grey)." : "Playing (pad green)."
        toolTip = "Click the pad to mute or unmute. \(state) Shift-click or click the track name to edit this track (double-click selects in the other modes). Option-click to monitor this voice\(monitored ? " (monitored now)" : "")."
    }
    /// Pad LED as the machine lights it in the current mode.
    /// - Parameters:
    ///   - led: colour, or nil = grey unlit rubber.
    ///   - ring: outline (the monitored voice, or the pad the inspector shows).
    func show(led: RytmPadLED?, ring: Bool) {
        self.led = led; self.ring = ring
        let rubber = RytmFinish.current.pads
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let look = Self.look, level = CGFloat(led?.level ?? 0)
        if let led {
            // Lit rubber: the LED colour over the face, dimmed a little toward the moulded edge; the light itself is the radial core on top.
            ledFill.backgroundColor = (led.bottom.blended(withFraction: look.ledDarken, of: .black) ?? led.bottom).withAlphaComponent(look.ledFillAlpha * level).cgColor
            let hot = led.top.blended(withFraction: look.ledHotWhite, of: .white) ?? led.top
            ledCore.colors = [hot, led.top, led.bottom, led.bottom.withAlphaComponent(look.ledEdgeAlpha)].map(\.cgColor)
            ledFill.shadowColor = led.top.cgColor
        } else {
            ledFill.backgroundColor = nil
        }
        ledFill.shadowOpacity = look.ledHaloOpacity * Float(level)
        ledCore.opacity = Float(level)
        ringLayer.borderWidth = ring ? look.ringWidth : 0
        ringLayer.borderColor = rubber.ring.cgColor
        CATransaction.commit()
    }
    /// Boot sequence light; `.off` hides it. Called once per animation frame, so implicit animations are off.
    func showBoot(_ pad: RytmPadLight) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let look = Self.look, colour = NSColor(srgbRed: pad.red, green: pad.green, blue: pad.blue, alpha: 1)
        bootLight.opacity = Float(pad.level)
        bootLight.backgroundColor = colour.withAlphaComponent(look.bootAlpha).cgColor
        bootLight.shadowColor = colour.cgColor; bootLight.shadowOpacity = min(1, Float(pad.level) * look.bootHaloOpacity)
        bootCore.opacity = Float(pad.core)
        CATransaction.commit()
    }
    /// Powered (Rytm connected) or dark and disabled; fades over `duration` seconds.
    func setPowered(_ powered: Bool, duration: Double = 0) {
        CATransaction.begin(); CATransaction.setAnimationDuration(duration); CATransaction.setDisableActions(duration == 0)
        unpowered.opacity = powered ? 0 : 1
        CATransaction.commit()
        caption.alphaValue = powered ? 1 : Self.look.unpoweredCaptionAlpha
    }
    /// Red track label on the editing track (shown in every PADS mode; PLAY also lights the pad red).
    func showSelected(_ selected: Bool) {
        self.selected = selected
        caption.textColor = selected ? RytmPadLED.red.top : RytmFinish.current.pads.caption
    }
    /// Label under the pad: a mode's own text (CHRO note name), or nil for the track name.
    func showLabel(_ text: String?) {
        let label = text.map(panelPixelText) ?? trackLabel
        if caption.stringValue != label { caption.stringValue = label }
    }
    /// The pressed sprite while the mouse holds the pad (a momentary press, separate from any lit state).
    func showPressed(_ down: Bool) {
        guard let art = Self.art else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        body.contents = down ? art.pressed : art.idle
        CATransaction.commit()
    }
    /// Lights the pad white and fades it back to dark (ECO: a short plain flash, no Core Animation).
    func flash() {
        light.removeAnimation(forKey: "flash")
        flashOff?.cancel(); flashOff = nil
        guard RytmUIClock.shared.animationsEnabled else { return flashPlain() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0; fade.duration = Self.look.flashSeconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        light.add(fade, forKey: "flash")
    }
    private func flashPlain() {
        CATransaction.begin(); CATransaction.setDisableActions(true); light.opacity = 1; CATransaction.commit()
        let off = DispatchWorkItem { [weak self] in
            CATransaction.begin(); CATransaction.setDisableActions(true); self?.light.opacity = 0; CATransaction.commit()
        }
        flashOff = off
        DispatchQueue.main.asyncAfter(deadline: .now() + RytmPad.plainFlashSeconds, execute: off)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let onLabel = convert(event.locationInWindow, from: nil).y < RytmMetrics.caption
        pressing = false
        if event.modifierFlags.contains(.option) { onMonitor?() }
        else if event.modifierFlags.contains(.shift) || onLabel { onSelect?() }
        else { pressing = true; showPressed(true); onPress?() }
    }
    override func mouseUp(with event: NSEvent) { if pressing { pressing = false; showPressed(false); onRelease?() } }
    override func rightMouseDown(with event: NSEvent) { onMonitor?() }
    override func scrollWheel(with event: NSEvent) { if onScroll?(event) != true { super.scrollWheel(with: event) } }
}

/// Internal views of the Rytm panel; the header keys switch between them without leaving the RYTM popover.
enum RytmView: Int, CaseIterable {
    case pads, sampler, recorder, mixer, sidecar
    var title: String { ["PADS", "SOUND", "REC", "MIXR", "SDCR"][rawValue] }
    var help: String {
        ["The 12 pads, mutes, monitoring and the virtual screen",
         "Per-track sound editor: SECTIONS (all ten groups), TRIG, SRC, SMPL, FLTR, AMP, LFO, plus SAMPLING, LIBRARY and FX",
         "Record Main, the eight voices and the inputs over Overbridge",
         "Level mixer: Mac stem mix or the Rytm's kit levels and routing",
         "Sidecar (the Raspberry Pi expander): stream, CPU, temperature, voices, card and pairing"][rawValue]
    }
}

/// Analog Rytm panel: grey pads, white-lit keys and the shared clock / transport / footer block, in the GREY or BLACK finish.
extension LaneControls {
    /// Runs first in `init`, like `adoptOctaLook`.
    func adoptRytmLook(in view: NSView) {
        // MKII transport LEDs: PLAY green, STOP white, RECORD red (RytmTransport.swift); other keys light white.
        adoptHardwareLook(in: view, light: rytmWhite, transportLights: [ledPlayGreen, ledPlayGreen, ledStopWhite])
        // The MKII sprites (Buttons/) replace the drawn transport keys; their LEDs are still lit only from `rytmTransportLights`.
        for (key, name) in [(transportPlay, "play"), (transportStop, "stop")] { (key.cell as? HardwareKeyCell)?.art = RytmButtonArt.named(name, legend: true) }
        buildRytmRecordKey(in: view)
        rytmMonitorLabel.font = panelFont(10); rytmMonitorLabel.textColor = .secondaryLabelColor
        channelGrid.addSubview(rytmMonitorLabel); channelGrid.addSubview(rytmDisplay)
        for page in RytmView.allCases {
            let key = panelKey(title: page.title, action: #selector(rytmViewClicked(_:)), family: .navigation, light: rytmWhite)
            key.setButtonType(.momentaryPushIn); key.tag = page.rawValue; key.toolTip = page.help
            view.addSubview(key); rytmViewKeys.append(key)
        }
        let monitor = panelKey(title: "INPUT MONITOR", action: #selector(rytmInputMonitorClicked), family: .function, light: .systemGreen)
        monitor.setButtonType(.momentaryPushIn)
        let source = panelKey(title: "SRC", action: #selector(rytmSampleSourceClicked), family: .function, light: rytmWhite)
        source.setButtonType(.momentaryPushIn)
        source.toolTip = "Sampler SRC: what the Rytm samples from (inputs L+R, L or R). Selecting it does not make anything audible."
        channelGrid.addSubview(monitor); channelGrid.addSubview(source)
        rytmInputMonitorKey = monitor; rytmSourceKey = source
        buildRytmPadModes(in: view)
        updateRytmViewKeys()
        installRytmFinishSwitch(in: view)
        installRytmPerformanceSwitch(in: view)
        RytmUIClock.shared.attachPanel(view)
    }
    @objc func rytmViewClicked(_ sender: NSButton) { RytmView(rawValue: sender.tag).map(showRytmView) }
    /// Switches the panel to PADS, SAMPLER, RECORDER or MIXER. The sub-views are made once and kept, so a running take,
    /// the Mac mix, mutes, clock and transport all carry on across switches and popover closes.
    func showRytmView(_ next: RytmView) {
        guard let link = rytmLink, let view = container else { return }
        if next == .mixer, let mixer, mixer.isDetached { mixer.showWindow(); return }
        if next == .mixer && mixer == nil {
            let panel = RytmMixerPanel(owner: self, link: link)
            panel.detachChanged = { [weak self] in self?.rytmMixerDetachChanged() }
            mixer = panel
        }
        if next == .recorder && rytmRecorder == nil {
            let recorder = RytmRecorderPanel()
            recorder.onRecordingChanged = { [weak self] in self?.updateRytmViewKeys() }
            rytmRecorder = recorder
        }
        if next == .sampler && rytmSampler == nil {
            let sampler = RytmSamplerWorkspace(mixer: link)
            sampler.showView = { [weak self] view in self?.showRytmView(view) }
            sampler.showPadMode = { [weak self] mode in
                guard let self else { return }
                self.showRytmView(.pads)
                if self.rytmPadModes.mode != mode || self.rytmPadModes.editing { self.applyRytmPadMode(key: mode, hold: false) }
            }
            sampler.trackChanged = { [weak self] _ in self?.showRytmMutes() }
            sampler.auditioned = { [weak self] track in self?.autoCueRytm(track: track) }
            rytmSampler = sampler
        }
        if next == .sidecar && rytmSidecar == nil { rytmSidecar = SidecarPanel(link: SidecarWatch.shared.link) }
        for panel in [mixer?.view, rytmRecorder?.view, rytmSampler?.view, rytmSidecar?.view].compactMap({ $0 }) where panel.superview == nil { view.addSubview(panel) }
        if rytmView != next {
            if rytmView == .mixer { mixer?.deactivate() }
            if rytmView == .recorder { rytmRecorder?.deactivate() }
            if rytmView == .sampler { rytmSampler?.deactivate() }
            if rytmView == .sidecar { rytmSidecar?.deactivate() }
        }
        rytmView = next
        if next == .mixer { mixer?.activate() }
        if next == .recorder { rytmRecorder?.activate() }
        if next == .sampler { rytmSampler?.activate() }
        if next == .sidecar { rytmSidecar?.activate() }
        layoutRytm()
    }
    /// The open view's key is lit; RECORDER carries a red LED while a take runs, even from another view.
    func updateRytmViewKeys() {
        for key in rytmViewKeys {
            // A click can latch `state`, which the cell also draws as lit; only the open view may light its key.
            key.state = .off
            setOctaLit(key, key.tag == rytmView.rawValue)
            let recording = key.tag == RytmView.recorder.rawValue && rytmRecorder?.isRecording == true
            let detached = key.tag == RytmView.mixer.rawValue && mixer?.isDetached == true
            let led: NSColor? = recording ? .systemRed : detached ? rytmWhite : nil
            if let cell = key.cell as? HardwareKeyCell, cell.ledColor != led { cell.ledColor = led; key.needsDisplay = true }
            if key.tag == RytmView.mixer.rawValue { key.toolTip = detached ? "The mixer is open in its own window: click to bring it to the front." : RytmView.mixer.help }
        }
    }
    /// The mixer moved into its window (the panel falls back to PADS) or back into the panel.
    func rytmMixerDetachChanged() {
        guard let mixer, let view = container else { return }
        if mixer.isDetached {
            if rytmView == .mixer { showRytmView(.pads) }
        } else {
            if mixer.view.superview == nil { view.addSubview(mixer.view) }
            if rytmView != .mixer { mixer.deactivate() }
            layoutRytm()
        }
        updateRytmViewKeys()
    }
    /// Messages from the shared Rytm link go to the panel status line and, when it exists, the mixer's.
    func showRytmLinkStatus(_ text: String) {
        status.stringValue = panelPixelText(text)
        mixer?.status.stringValue = text
    }
    /// All twelve pads, always (also while the Rytm is unplugged), then Main Out and the inputs as keys (tag = choice index).
    /// The pads are made once and survive every reload, so a running boot or power-off is never cut short or replayed.
    func renderRytmPads() {
        if rytmPads.isEmpty {
            for track in 0..<12 {
                let pad = RytmPad(track: track, name: rytmPadName(track))
                pad.onMonitor = { [weak self] in self?.rytmPadAltPressed(track) }
                pad.onPress = { [weak self] in self?.rytmPadPressed(track) }
                pad.onSelect = { [weak self] in self?.selectRytmEditTrack(track) }
                pad.onRelease = { [weak self] in self?.rytmPadReleased(track) }
                pad.onScroll = { [weak self] event in self?.rytmPadsScrolled(event) ?? false }
                pad.setPowered(rytmPower.phase.playable)
                channelGrid.addSubview(pad); rytmPads.append(pad)
            }
            rytmPairedTracks.forEach { _ in channelGrid.addSubview(RytmPairMark()) }
        }
        for (index, choice) in choices.enumerated() where choice.index < 2 || choice.index > 9 {
            let option = panelKey(title: choice.name, action: #selector(selectChannels(_:)), family: .navigation, light: rytmWhite)
            option.setButtonType(.pushOnPushOff)
            option.tag = index
            channelGrid.addSubview(option); channelButtons.append(option)
        }
    }
    /// Pad click: flips the track's mute on the Rytm (CC 94 on its MIDI channel), from the state the Rytm reported.
    func toggleRytmMute(_ track: Int) {
        guard rytmPower.phase.playable, let link = rytmLink else { status.stringValue = "RYTM OFFLINE: connect the Rytm by USB to mute tracks."; return }
        guard link.settingsReady else { status.stringValue = panelPixelText("Waiting for the Rytm's mute state. Nothing was sent."); return }
        let muting = !link.muted[track]
        status.stringValue = panelPixelText("\(rytmPadName(track)) \(muting ? "muted" : "unmuted")")
        link.setMute(track, enabled: muting)
        link.changed?()
    }
    /// INPUT MONITOR = the Rytm's sampler MON, the setting that makes its audio inputs audible on its own outputs
    /// (sequencer running or stopped). Written over SysEx; the key lights only once the Rytm's read-back says ON.
    @objc func rytmInputMonitorClicked() {
        rytmInputMonitorKey?.state = .off
        guard let link = rytmSettingsLink(for: "INPUT MONITOR") else { return }
        let on = !link.samplerMonitor
        status.stringValue = panelPixelText("INPUT MONITOR \(on ? "ON" : "OFF") sent. Waiting for the Rytm to confirm…")
        link.setSamplerMonitor(on)
    }
    /// Steps the sampler SRC through inputs L+R → L → R (sampling selection only; never changes what is heard).
    @objc func rytmSampleSourceClicked() {
        rytmSourceKey?.state = .off
        guard let link = rytmSettingsLink(for: "SRC") else { return }
        let next: UInt8 = link.samplerSource < 2 ? link.samplerSource + 1 : 0
        status.stringValue = panelPixelText("Sampler SRC \(rytmSamplerSources[Int(next)]) sent. Waiting for the Rytm to confirm…")
        link.setSamplerSource(next)
    }
    /// The link when the Rytm is online, its settings are read and no other sampler write is in flight; otherwise says why.
    private func rytmSettingsLink(for control: String) -> RytmMixerLink? {
        guard rytmPower.phase.playable, let link = rytmLink else { status.stringValue = panelPixelText("RYTM OFFLINE: connect the Rytm by USB to use \(control)."); return nil }
        guard link.settingsReady else { status.stringValue = panelPixelText("Waiting for the Rytm's settings. Nothing was sent."); return nil }
        guard !link.settingsWritePending else { status.stringValue = panelPixelText("Still waiting for the Rytm to confirm the last sampler change."); return nil }
        return link
    }
    /// AUTO CUE: pad hits route CUE to their voice. CUE itself is locked on either way, so pads stay audible.
    var rytmAutoCue: Bool { startMachine.state == .on }
    func rytmAutoCueChanged() {
        monitorDefaults.set(rytmAutoCue, forKey: "rytmAutoCue")
        status.stringValue = panelPixelText(rytmAutoCue ? "AUTO CUE ON: pad hits route CUE to their voice." : "AUTO CUE OFF: pads still play; CUE stays on the output you pick.")
    }
    /// Routes CUE to the track's voice when AUTO CUE is on and it is not already there.
    func autoCueRytm(track: Int) {
        guard rytmAutoCue, let choice = rytmVoiceChoice(track), choice != selectedPair else { return }
        select(choice: choice)
    }
    /// A note from the Rytm flashes its pads. With the transport stopped it is a physical pad hit (the sequencer is silent),
    /// so AUTO CUE follows it; while playing, sequencer notes never move CUE.
    func rytmNoteReceived(channel: UInt8) {
        flashRytmPads(channel: channel)
        guard rytmAutoCue, transport?.snapshot().0.playing != true, let link = rytmLink,
              let track = link.channels.prefix(12).firstIndex(of: channel) else { return }
        autoCueRytm(track: track)
    }
    /// Index of the track's mono voice channel in `choices`, nil without the 12-channel USB audio.
    func rytmVoiceChoice(_ track: Int) -> Int? { choices.firstIndex { $0.mono && $0.index == rytmTrackChannel(track) } }
    func selectRytmTrack(_ track: Int) {
        guard let choice = rytmVoiceChoice(track) else {
            status.stringValue = "Voice monitoring needs the Rytm's 12-channel USB audio."; return
        }
        select(choice: choice)
    }
    /// Flashes every pad whose track listens on `channel` (a note the Rytm played).
    func flashRytmPads(channel: UInt8) {
        guard let link = rytmLink else { return }
        for pad in rytmPads where link.channels.indices.contains(pad.track) && link.channels[pad.track] == channel {
            pad.flash(); rytmScreenStatus.lastPad = rytmPadName(pad.track)
        }
    }
    /// Mute LEDs from the Rytm's own mutes, the monitored-voice ring, INPUT MONITOR / SRC from the settings read-back,
    /// and a green LED on the Mac INPUT keys while the Rytm's MON is on.
    func showRytmMutes() {
        guard preferred == "rytm", let link = rytmLink else { return }
        let selectedChannel = choices.indices.contains(selectedPair) ? choices[selectedPair].index : -1
        let chromatic = rytmPadModes.mode == .chromatic
        rytmPads.forEach { $0.showSelected($0.track == rytmPadModes.selectedTrack); if !chromatic { $0.showLabel(rytmKeyboard?.padLabel($0.track)) } }
        // SCNE / PERF draw lock counts on the pads instead of mutes.
        if rytmPadModes.mode.macroKind != nil { showRytmMacros() } else if !chromatic {
            for pad in rytmPads {
                let monitored = rytmTrackChannel(pad.track) == selectedChannel
                if rytmPadModes.mode == .play { pad.show(led: rytmPlayLED(pad: pad.track, selected: rytmPadModes.selectedTrack), ring: monitored) }
                else { pad.show(muted: link.settingsReady ? link.muted[pad.track] : nil, monitored: monitored) }
            }
        }
        for option in channelButtons where choices.indices.contains(option.tag) && choices[option.tag].index >= 10 {
            let monitoring = link.settingsReady && link.samplerMonitor
            let led: NSColor? = monitoring ? .systemGreen : nil
            if let cell = option.cell as? HardwareKeyCell, cell.ledColor != led { cell.ledColor = led; option.needsDisplay = true }
            option.toolTip = "Plays this Rytm input's USB channel on the Mac." + (link.settingsReady ? (monitoring ? " INPUT MONITOR (MON) is on." : " INPUT MONITOR (MON) is off on the Rytm.") : "")
        }
        showRytmSamplerKeys(link)
        rytmKeyboard?.refreshStrip()
        if chromatic { showRytmChromatic { rytmTrackChannel($0.track) == selectedChannel } }
        else { channelLabel.stringValue = panelPixelText(rytmMuteLegend(globalReady: link.globalReady, settingsReady: link.settingsReady, muteDest: link.muteDest, paramOutput: link.paramOutput)) }
    }
    func showRytmSamplerKeys(_ link: RytmMixerLink) {
        if let key = rytmInputMonitorKey {
            let monitoring = link.settingsReady && link.samplerMonitor
            key.state = .off
            setOctaLit(key, monitoring)
            let led: NSColor? = link.settingsWriteFailed ? .systemRed : monitoring ? .systemGreen : nil
            if let cell = key.cell as? HardwareKeyCell, cell.ledColor != led { cell.ledColor = led; key.needsDisplay = true }
            key.isEnabled = link.settingsReady
            key.toolTip = !link.settingsReady ? "Waiting for the Rytm's settings (MON is read from the machine, never assumed)."
                : link.settingsWriteFailed ? "The Rytm did not confirm the change. Set it on the machine: SAMPLING menu > MON."
                : "Rytm sampler MON is \(monitoring ? "ON: the inputs are audible on the Rytm's outputs (Main Out)" : "OFF: the inputs are silent on the Rytm"). Click to switch."
        }
        if let key = rytmSourceKey {
            let name = Int(link.samplerSource) < rytmSamplerSources.count ? rytmSamplerSources[Int(link.samplerSource)] : "--"
            let title = "SRC " + (link.settingsReady ? name : "--")
            if key.title != title { key.title = title }
            key.isEnabled = link.settingsReady
        }
    }
    /// Header (title + PADS / RECORDER / MIXER), then the open view, then the shared machine controls. PADS = pads on the left
    /// in the machine's order and the Monitor column on the right; RECORDER and MIXER take the same place at their own height.
    func layoutRytm() {
        let m = PanelMetrics.self, r = RytmMetrics.self
        let pads = rytmView == .pads
        let contentTop: CGFloat = pads ? 86 : 66
        let contentHeight: CGFloat
        switch rytmView {
        case .pads: contentHeight = r.gridHeight + rytmPadModesExtraHeight
        case .sampler: contentHeight = RytmSamplerMetrics.height
        case .recorder: contentHeight = RecorderMetrics.height
        case .mixer: contentHeight = RytmMixerMetrics.height
        case .sidecar: contentHeight = SidecarMetrics.height
        }
        let below = contentTop + contentHeight
        let height = below + machineControlsHeight + Self.rytmSettingsRowHeight, right = m.width - m.margin
        func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ boxHeight: CGFloat) -> NSRect { panelRect(x, top, width, boxHeight, panelHeight: height) }
        let titleWidth = layoutPanelTitle("Analog Rytm MKII", panelHeight: height)
        rytmFinishSwitch.frame = box(m.margin + 2, 41, RytmFinishSwitch.size.width, RytmFinishSwitch.size.height)
        let keyCount = CGFloat(RytmView.allCases.count)
        let keyWidth = min(120, (right - m.margin - titleWidth - 16) / keyCount - 6)
        for (index, key) in rytmViewKeys.enumerated() {
            key.frame = box(right - keyCount * (keyWidth + 6) + 6 + CGFloat(index) * (keyWidth + 6), 14, keyWidth, 40)
        }
        // The keyboard's KBD / SEQ indicator sits beside GREY | BLACK, the same height, so the header keys keep their size.
        let keyboardKeyX = m.margin + 2 + RytmFinishSwitch.size.width + 8
        rytmKeyboard?.captureKey.frame = box(keyboardKeyX, 41, 56, RytmFinishSwitch.size.height)
        rytmKeyboard?.helpKey.frame = box(keyboardKeyX + 56 + 6, 41, 26, RytmFinishSwitch.size.height)
        updateRytmViewKeys()
        channelLabel.isHidden = !pads; channelGrid.isHidden = !pads
        if mixer?.isDetached != true { mixer?.view.isHidden = rytmView != .mixer }
        rytmRecorder?.view.isHidden = rytmView != .recorder
        rytmSampler?.view.isHidden = rytmView != .sampler
        rytmSidecar?.view.isHidden = rytmView != .sidecar
        rytmSidecar?.view.frame = box(0, contentTop, m.width, SidecarMetrics.height)
        rytmSampler?.view.frame = box(0, contentTop + 8, m.width, RytmSamplerMetrics.height)
        if mixer?.isDetached != true { mixer?.view.frame = box(0, contentTop, m.width, RytmMixerMetrics.height) }
        rytmRecorder?.view.frame = box(0, contentTop, m.width, RecorderMetrics.height)
        channelLabel.font = panelFont(10); channelLabel.textColor = .secondaryLabelColor
        // The PLAY | MUTE | CHRO | SCNE | PERF keys take the left of this row; the mute legend keeps the rest.
        let modeKeysWidth = CGFloat(RytmPadMode.allCases.count) * (RytmMacroMetrics.modeKeyWidth + 4) + 8
        channelLabel.frame = box(m.margin + modeKeysWidth, 62, right - m.margin - modeKeysWidth, 18)
        channelLabel.lineBreakMode = .byTruncatingTail
        channelGrid.frame = box(m.margin, 86, right - m.margin, r.gridHeight)
        layoutRytmPadModes(gridBottom: 86 + r.gridHeight, panelHeight: height)
        let frames = rytmPadLayout()
        for pad in rytmPads { pad.frame = frames[pad.track] }
        for (mark, frame) in zip(channelGrid.subviews.compactMap { $0 as? RytmPairMark }, rytmPairMarkLayout()) { mark.frame = frame }
        let columnWidth = right - m.margin - r.monitorX
        rytmMonitorLabel.frame = NSRect(x: r.monitorX + 3, y: r.gridHeight - 20, width: columnWidth, height: 18)
        for (index, option) in channelButtons.enumerated() {
            option.frame = index == 0
                ? NSRect(x: r.monitorX, y: r.gridHeight - 72, width: columnWidth, height: 46)
                : NSRect(x: r.monitorX + CGFloat(index - 1) * (columnWidth / 2 + 4), y: r.gridHeight - 124, width: columnWidth / 2 - 4, height: 46)
        }
        // INPUT MONITOR (audible, the Rytm's MON) and SRC (sampling selection) between the input keys and the screen.
        rytmInputMonitorKey?.frame = NSRect(x: r.monitorX, y: r.displayHeight + 6, width: columnWidth - 86, height: 40)
        rytmSourceKey?.frame = NSRect(x: r.monitorX + columnWidth - 80, y: r.displayHeight + 6, width: 80, height: 40)
        rytmDisplay.frame = NSRect(x: r.monitorX, y: 0, width: columnWidth, height: r.displayHeight)
        let dividers = layoutRytmMachineControls(below: below, panelHeight: height)
            + [layoutRytmSettingsRow(top: below + machineControlsHeight, panelHeight: height, titleWidth: titleWidth)]
        let header = box(m.margin, 60, right - m.margin, 1)
        switch rytmView {
        case .pads: octaBackground.dividers = dividers + [box(m.margin + r.monitorX - 20, 90, 1, r.gridHeight - 8)]
        case .recorder:
            let origin = rytmRecorder?.view.frame.origin ?? .zero
            octaBackground.dividers = dividers + [header] + (rytmRecorder?.dividers ?? []).map { $0.offsetBy(dx: origin.x, dy: origin.y) }
        case .mixer, .sampler, .sidecar: octaBackground.dividers = dividers + [header]
        }
    }
}

/// Analog Rytm power: the connection phase drives the screen and the pads; MIDI and audio never wait on it.
extension LaneControls {
    /// Called from the transport poll (every 50 ms, every machine row): advances the phase and the main-screen readout.
    /// - Parameters:
    ///   - present: the Rytm MIDI destination exists.
    ///   - state: the machine transport as last sent or received.
    func updateRytmPower(present: Bool, state: TransportState) {
        let now = ProcessInfo.processInfo.systemUptime
        let before = (phase: rytmPower.phase, start: rytmPower.phaseStart)
        if rytmPower.update(present: present, now: now) {
            rytmBootTimeAtLoss = before.phase == .booting ? now - before.start : nil
            rytmPhaseChanged()
        }
        rytmScreenStatus.bpm = String(format: "%.1f", transport?.clockBPM ?? 120)
        rytmScreenStatus.playing = state.playing
        rytmScreenStatus.paused = state.paused
        rytmScreenStatus.record = rytmRecord
        rytmScreenStatus.clockOut = transport?.clockRunning == true
        if rytmPower.phase == .online { rytmDisplay.content = .status(rytmScreenStatus) }
    }
    /// Sets the resting look of a phase and starts or stops the frame timer for the two animated phases.
    func rytmPhaseChanged() {
        let phase = rytmPower.phase
        switch phase {
        case .offline:
            rytmPads.forEach { $0.showBoot(.off); $0.setPowered(false) }
            rytmDisplay.brightness = 1; rytmDisplay.content = .offline(alpha: 1)
        case .connecting:
            rytmDisplay.brightness = 1; rytmDisplay.content = .dark
        case .booting:
            rytmPads.forEach { $0.setPowered(true) }
            rytmScreenStatus.lastPad = nil
        case .online:
            rytmPads.forEach { $0.showBoot(.off); $0.setPowered(true) }
            rytmDisplay.brightness = 1; rytmDisplay.content = .status(rytmScreenStatus)
        case .disconnected:
            rytmPads.forEach { $0.setPowered(false, duration: RytmShutdown.padFade) }
        }
        if phase.playable { showRytmMutes() } else { rytmPads.forEach { $0.toolTip = "RYTM OFFLINE: connect the Rytm by USB to mute this pad." } }
        let animated = phase == .booting || phase == .disconnected
        if animated && rytmAnimator == nil {
            rytmAnimator = RytmUIClock.shared.add(.animation, view: channelGrid, polls: true) { [weak self] in self?.renderRytmPowerFrame() }
        } else if !animated { rytmAnimator = nil }
        renderRytmPowerFrame()
    }
    /// One frame of the boot or the power-off, from the time spent in the phase (never from a frame count),
    /// so a closed popover or a busy main thread only skips frames. With animations off (ECO) the phase shows
    /// its resting look instead: powered pads and a dark screen while booting, dark pads and RYTM OFFLINE after a loss.
    func renderRytmPowerFrame() {
        guard RytmUIClock.shared.animationsEnabled else { return renderRytmPowerRest() }
        let elapsed = ProcessInfo.processInfo.systemUptime - rytmPower.phaseStart
        switch rytmPower.phase {
        case .booting:
            for pad in rytmPads { pad.showBoot(RytmBoot.padLight(track: pad.track, at: elapsed)) }
            rytmDisplay.brightness = 1; rytmDisplay.content = .boot(RytmBoot.screen(at: elapsed))
        case .disconnected:
            let fade = RytmShutdown.fade(at: elapsed)
            for pad in rytmPads {
                var light = rytmBootTimeAtLoss.map { RytmBoot.padLight(track: pad.track, at: $0) } ?? .off
                light.level *= fade; light.core *= fade
                pad.showBoot(light)
            }
            if elapsed < RytmShutdown.screenFade { rytmDisplay.brightness = 1 - elapsed / RytmShutdown.screenFade }
            else { rytmDisplay.brightness = 1; rytmDisplay.content = .offline(alpha: RytmShutdown.offlineAlpha(at: elapsed)) }
        default: break
        }
    }
    private func renderRytmPowerRest() {
        switch rytmPower.phase {
        case .booting: rytmPads.forEach { $0.showBoot(.off) }; rytmDisplay.brightness = 1; rytmDisplay.content = .dark
        case .disconnected: rytmPads.forEach { $0.showBoot(.off) }; rytmDisplay.brightness = 1; rytmDisplay.content = .offline(alpha: 1)
        default: break
        }
    }
}

/// Self-test for the in-panel views, the mute LED hit area and the sampler MON / SRC settings write; sends no MIDI.
/// - Returns: the PASS line.
func rytmInPanelSelfTest() -> String {
    // Settings dump: patch MON + SRC, encode, decode; the writer's "re-encodes exactly" guard must hold.
    var raw = [UInt8](repeating: 0, count: Int(AR_SETTINGS_SZ)); raw[3] = 3
    raw[RytmSettingsOffset.samplerMonitor] = 1; raw[RytmSettingsOffset.samplerSource] = 2
    var meta = ar_sysex_meta_t(); meta.obj_type = sU8(AR_TYPE_SETTINGS.rawValue)
    guard let syx = encodeRytmDump(raw, meta: meta, with: ar_settings_raw_to_syx) else { preconditionFailure("settings encode failed") }
    precondition(syx.count == Int(AR_SETTINGS_SYX_SZ) && syx.first == 0xF0 && syx.last == 0xF7, "settings dump is one FW 1.70 SysEx message")
    var decoded = [UInt8](repeating: 0, count: 32768), length = UInt32(0), readMeta = ar_sysex_meta_t()
    precondition(ar_settings_syx_to_raw(&decoded, syx, UInt32(syx.count), &length, &readMeta).rawValue == 0, "settings decode failed")
    let back = Array(decoded.prefix(Int(length)))
    precondition(back == raw && back[0x1E] == 1 && back[0x1C] == 2, "MON @0x1E and SRC @0x1C survive the round trip")
    precondition(encodeRytmDump(back, meta: readMeta, with: ar_settings_raw_to_syx) == syx, "decoded dump re-encodes byte for byte")
    precondition(rytmSamplerSources.count == 15 && rytmSamplerSources[0] == "L+R" && rytmSamplerSources[11] == "MAIN", "SRC names follow libanalogrytm")
    // Pad: any click mutes, Option-click picks the voice.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 120), styleMask: .borderless, backing: .buffered, defer: true)
    let pad = RytmPad(track: 0, name: "BD")
    window.contentView?.addSubview(pad)
    var log: [String] = []
    pad.onMonitor = { log.append("monitor") }
    pad.onPress = { log.append("press") }
    pad.onSelect = { log.append("select") }
    func click(_ y: CGFloat, _ flags: NSEvent.ModifierFlags = [], count: Int = 1) {
        guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 44, y: y), modifierFlags: flags, timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { return }
        pad.mouseDown(with: event)
    }
    click(60); click(6); click(60, .shift); click(60, .option)
    precondition(log == ["press", "select", "select", "monitor"], "pad face presses, track label and Shift-click select, Option-click monitors")
    log = []; click(60); click(60, count: 2); click(60, count: 3)
    precondition(log == ["press", "press", "press"], "every face click plays (no double-click select); only Shift-click or the label selects")
    let pads = rytmPadLayout()
    precondition(zip(rytmPairedTracks, rytmPairMarkLayout()).allSatisfy { pads[$0].maxX == $1.minX && $1.maxX == pads[$0 + 1].minX }, "|| marks fill the gap between paired pads")
    // Views fit the 720 pt popover.
    precondition(RytmView.allCases.map(\.title) == ["PADS", "SOUND", "REC", "MIXR", "SDCR"], "five internal Rytm views")
    precondition(RytmSamplerMetrics.height + 74 + 210 < 800, "sampler view stays under 800 pt")
    for width in [PanelMetrics.width - 2 * PanelMetrics.margin, 1400] {
        for (count, scale) in [(13, CGFloat(1.25)), (9, CGFloat(1.9))] {
            let frames = RytmMixerMetrics.stripFrames(count: count, width: width, height: 300, lastScale: scale, maxWidth: 96)
            precondition(frames.count == count && frames.first!.minX >= 0 && frames.last!.maxX <= width, "mixer strips fit \(width) pt")
            precondition(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX }, "mixer strips never overlap")
            precondition(frames.last!.minX - frames[count - 2].maxX >= RytmMixerMetrics.groupGap, "MAIN / FX set apart")
        }
    }
    precondition(RytmMixerMetrics.stripFrames(count: 13, width: 672, height: 300, lastScale: 1.25, maxWidth: 76)[0].width >= 44, "13 machine strips stay readable in the panel")
    precondition(max(RecorderMetrics.height, RytmMixerMetrics.height) + 66 + 210 < 800, "recorder and mixer views stay under 800 pt")
    return "PASS: Rytm in-panel PADS / RECORDER / MIXER, pad click mutes, || between paired pads, MON @0x1E + SRC @0x1C settings round trip"
}

extension LaneControls: RytmMixerHost {}

/// Rytm panel: the shared clock / transport / monitor block, regrouped under captions (CLOCK · TRANSPORT, then MONITOR ·
/// APP) with the CUE key first in its row. Same controls and actions as `layoutMachineControls`, which the Octatrack keeps.
extension LaneControls {
    func layoutRytmMachineControls(below: CGFloat, panelHeight height: CGFloat) -> [NSRect] {
        let m = PanelMetrics.self
        let right = m.width - m.margin
        func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ boxHeight: CGFloat) -> NSRect { panelRect(x, top, width, boxHeight, panelHeight: height) }
        octaBackground.frame = NSRect(x: 0, y: 0, width: m.width, height: height)
        let captions = [("CLOCK", m.margin, 14.0), ("TRANSPORT", right - 312, 14.0), ("MONITOR", m.margin, 112.0), ("APP", right - 210, 112.0)]
        while rytmSectionLabels.count < captions.count {
            let label = NSTextField(labelWithString: ""); label.font = panelFont(10); label.textColor = .tertiaryLabelColor
            container?.addSubview(label); rytmSectionLabels.append(label)
        }
        for (label, caption) in zip(rytmSectionLabels, captions) {
            label.stringValue = caption.0; label.frame = box(caption.1, below + caption.2, 120, 14)
        }
        clockToggle.frame = box(m.margin, below + 36, 130, 28)
        bpmField.font = panelFont(15); bpmLabel.font = panelFont(10)
        bpmField.frame = box(160, below + 36, 56, 26)
        bpmStepper.frame = box(216, below + 35, 19, 28)
        bpmLabel.frame = box(242, below + 40, 40, 18)
        tapTempoKey.frame = box(292, below + 30, 60, 60)
        transportStatus.font = panelFont(10); transportStatus.textColor = .secondaryLabelColor
        transportStatus.frame = box(m.margin, below + 68, 262, 30)
        // Square MKII key sprites, drawn at the slot's height and centred in it (aspect kept).
        for (index, key) in [transportRecord, transportPlay, transportStop].enumerated() {
            key.frame = box(right - 312 + CGFloat(index) * 108, below + 27, 96, 68)
        }
        button.frame = box(m.margin, below + 128, 80, 36)
        playbackMark.frame = box(m.margin + 88, below + 135, 28, 22)
        volumeLabel.font = panelFont(15)
        volumeLabel.frame = box(m.margin + 126, below + 136, 64, 20)
        volume.frame = box(m.margin + 192, below + 133, 120, 26)
        startMachine.frame = box(m.margin + 324, below + 133, 124, 28)
        // CUE is locked on for the Rytm; its AUTO CUE switch only chooses whether pad hits route CUE to their voice.
        startMachine.isHidden = false
        startMachine.title = "AUTO CUE"
        startMachine.toolTip = "ON: a pad hit (Mac pad, SAMPLER PLAY, or a Rytm pad while stopped) routes CUE to that voice. OFF: CUE stays where you put it. Pads play either way; nothing here sends Start."
        button.toolTip = "CUE is always on: the Rytm's audio stays open and reopens by itself after a reconnect."
        playbackMark.toolTip = button.toolTip
        for (index, item) in hardwareFooter.enumerated() {
            switch index {
            case 0, 1: item.frame = box(right - 210 + CGFloat(index) * 110, below + 128, 100, 36)
            default:
                (item as? NSTextField)?.alignment = .right; (item as? NSTextField)?.textColor = .secondaryLabelColor
                (item as? NSTextField)?.font = panelFont(10)
                (item as? NSTextField).map { $0.stringValue = panelPixelText($0.stringValue) }
                item.frame = box(right - 290, below + 178, 290, 18)
            }
        }
        status.font = panelFont(10); status.textColor = .secondaryLabelColor
        status.frame = box(m.margin, below + 172, 380, 32)
        let size = NSSize(width: m.width, height: height)
        container?.setFrameSize(size); sizeChanged?(size)
        return [box(m.margin, below + 8, right - m.margin, 1), box(m.margin, below + 104, right - m.margin, 1)]
    }
}
