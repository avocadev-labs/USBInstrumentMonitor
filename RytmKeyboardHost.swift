import Cocoa

/// Wires the Rytm keyboard control into the Rytm panel. One app-local NSEvent monitor (no global hooks, no Accessibility),
/// active only while the RYTM panel's window is key; key-ups are honoured from any window so nothing sticks. Every action
/// lands in the panel's own click methods through `RytmKeyboardPerformer`, so keyboard, mouse and MIDI share one state.
final class RytmKeyboardController: NSObject {
    unowned let owner: LaneControls
    let settings: RytmKeyboardSettings
    let engine: RytmKeyboardEngine
    let dispatcher: RytmActionDispatcher
    /// KBD key in the header: lit = capture on, orange LED = sequencer layer.
    let captureKey: NSButton
    /// ? key beside KBD: opens (or closes) the GUIDE tab of the reference, the same as ⌘K.
    let helpKey: NSButton
    let strip = RytmTrigStripView()
    let hints = RytmKeyHintOverlay()
    private(set) var reference: RytmKeyboardReferenceView?
    /// MUTE pads preselected with FUNC, labelled PRE until FUNC is released.
    private(set) var preselected: Set<Int> = []
    /// Set while the reference waits for a new key; gets the next key press instead of the engine.
    var recording: ((RytmKeyInput) -> Void)?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var tickTimer: Timer?
    private var retrigTimers: [Int: Timer] = [:]
    private var devicePresent: Bool?
    private var ringTimer: Timer?

    init(owner: LaneControls, view: NSView) {
        self.owner = owner
        settings = RytmKeyboardSettings()
        engine = RytmKeyboardEngine(bindings: settings.preset.bindings, timing: settings.preset.timing)
        dispatcher = RytmActionDispatcher(settings: settings, sequencer: RytmLocalSequencer())
        captureKey = owner.panelKey(title: "KBD", action: #selector(RytmKeyboardController.captureClicked), family: .indicator, light: rytmWhite, fontSize: 9)
        helpKey = owner.panelKey(title: "?", action: #selector(RytmKeyboardController.helpClicked), family: .indicator, light: rytmWhite, fontSize: 11)
        super.init()
        dispatcher.performer = owner
        for key in [captureKey, helpKey] { key.setButtonType(.momentaryPushIn); key.target = self; view.addSubview(key) }
        captureKey.action = #selector(captureClicked)
        helpKey.action = #selector(helpClicked)
        helpKey.toolTip = "Keyboard shortcuts guide (⌘K). Esc closes it."
        strip.isHidden = true
        strip.onTrig = { [weak self] key, down in self?.dispatcher.perform(RytmKeyCommand(action: .trig(key), phase: down ? .down : .up, layer: .sequencer)) }
        view.addSubview(strip)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in self?.handle(event) ?? event }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, note.object as? NSWindow === self.owner.container?.window else { return }
            self.cancelHeld(reason: nil)
        })
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            // A popover makes its first text field first responder on open; that would silently eat every key.
            guard let self, let window = note.object as? NSWindow, window === self.owner.container?.window, window.firstResponder is NSText else { return }
            window.makeFirstResponder(nil)
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cancelHeld(reason: nil)
        })
        showState()
    }
    deinit {
        monitor.map(NSEvent.removeMonitor)
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - Events

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window = owner.container?.window, let input = RytmKeyInput.from(event) else { return event }
        let ours = event.window === window && window.isKeyWindow
        // Key-downs only from the RYTM panel; ups and modifier changes from anywhere, so a released key never sticks.
        guard ours || input.kind != .down else { return event }
        if ours, input.kind == .down, let recording {
            guard !rytmModifierKeyCodes.contains(input.keyCode) else { return nil }
            recording(input); return nil
        }
        // The open reference is a modal context: only Esc and ⌘K (close) are ours, its search field and table get the rest.
        if ours, input.kind == .down, reference?.superview != nil {
            let closes = input.keyCode == 53 || (input.keyCode == 40 && input.mods == .command)
            if closes { _ = dismissReference(); return nil }
            return event
        }
        if input.kind == .flags { showHints(event.modifierFlags) }
        let result = engine.handle(input, env: environment(window))
        dispatcher.perform(result.commands)
        scheduleTick()
        return result.consumed ? nil : event
    }

    private func environment(_ window: NSWindow) -> RytmKeyEnvironment {
        RytmKeyEnvironment(textFocus: (window.firstResponder as? NSTextView)?.isEditable == true,
                           modal: NSApp.modalWindow != nil || window.attachedSheet != nil || reference?.superview != nil,
                           capture: settings.capture, sequencer: dispatcher.sequencerActive, view: owner.rytmView,
                           capsLockFunc: settings.preset.capsLockFunc)
    }

    private func scheduleTick() {
        tickTimer?.invalidate(); tickTimer = nil
        guard let deadline = engine.nextDeadline else { return }
        let timer = Timer(timeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.dispatcher.perform(self.engine.tick(now: ProcessInfo.processInfo.systemUptime))
            self.scheduleTick()
        }
        RunLoop.main.add(timer, forMode: .common); tickTimer = timer
    }

    /// Releases every held key with note offs (focus lost, modal, disconnect, capture off).
    /// - Parameter reason: shown on the status line when given.
    func cancelHeld(reason: String?) {
        let commands = engine.releaseAll()
        dispatcher.perform(commands)
        dispatcher.cancelAll()
        retrigTimers.values.forEach { $0.invalidate() }; retrigTimers = [:]
        tickTimer?.invalidate(); tickTimer = nil
        hideHints()
        if let reason, !commands.isEmpty { owner.say(reason) }
    }

    /// From the transport poll: a Rytm that disappears takes its held notes with it.
    func devicePresence(_ present: Bool) {
        defer { devicePresent = present }
        guard devicePresent == true, !present else { return }
        cancelHeld(reason: "Rytm MIDI disconnected: held keys released.")
    }

    @objc func captureClicked() {
        captureKey.state = .off
        dispatcher.perform(RytmKeyCommand(action: .toggleCapture, phase: .down))
    }
    @objc func helpClicked() {
        helpKey.state = .off
        if !dismissReference() { showReference(settings: false) }
    }

    // MARK: - State shown on the panel

    /// Capture / sequencer indicator, strip and layout after a keyboard state change.
    func showState() {
        let sequencer = dispatcher.sequencerActive
        if !settings.capture { cancelHeld(reason: nil) }
        captureKey.title = sequencer ? "SEQ" : "KBD"
        setOctaLit(captureKey, settings.capture)
        let led: NSColor? = sequencer ? .systemOrange : nil
        if let cell = captureKey.cell as? HardwareKeyCell, cell.ledColor != led { cell.ledColor = led; captureKey.needsDisplay = true }
        captureKey.toolTip = "Keyboard capture \(settings.capture ? "ON" : "OFF") (⌘J)\(sequencer ? " · SEQUENCER layer (⌘E): trig keys Q–I / A–K" : ""). ⌘K: shortcut reference. Hold ⌥ to see the keys."
        let wasHidden = strip.isHidden
        strip.isHidden = !(sequencer && owner.rytmView == .pads)
        if wasHidden != strip.isHidden { owner.layoutRytm() }
        refreshStrip()
    }

    /// Extra PADS height for the trig strip.
    var stripHeight: CGFloat { dispatcher.sequencerActive && owner.rytmView == .pads ? RytmTrigStripView.height + 8 : 0 }
    func layoutStrip(gridBottom: CGFloat, panelHeight: CGFloat) {
        let m = PanelMetrics.self
        strip.isHidden = stripHeight == 0
        strip.frame = panelRect(m.margin, gridBottom + 8, m.width - 2 * m.margin, RytmTrigStripView.height, panelHeight: panelHeight)
    }
    func refreshStrip() {
        guard !strip.isHidden else { return }
        let track = owner.editTrack, sequencer = dispatcher.sequencer, held = dispatcher.heldTrigs
        strip.cells = (0..<16).map { key in
            let trig = sequencer.trig(track: track, step: sequencer.step(forKey: key))
            return RytmTrigStripView.Cell(on: trig != nil, held: held[key] != nil, locked: !(trig?.locks.isEmpty ?? true),
                                          accent: trig?.accent == true, conditioned: (trig?.condition ?? 0) != 0)
        }
        strip.header = "SEQ · \(rytmTrackNames[track]) · PAGE \(sequencer.page + 1)/\(sequencer.pattern.pages) · LEN \(sequencer.pattern.length) · LOCAL EDITOR, NOT SENT TO THE RYTM"
    }

    /// MUTE preselection labels (PRE) until FUNC is released.
    func showPreselect(_ pads: Set<Int>) { preselected = pads; owner.showRytmMutes() }
    /// Label a pad gets from the keyboard state (PRE), or nil.
    func padLabel(_ track: Int) -> String? { preselected.contains(track) ? "PRE" : nil }

    // MARK: - Retrig (RTRG held + pad)

    func retrig(pad: Int, on: Bool) {
        retrigTimers.removeValue(forKey: pad)?.invalidate()
        guard on else { return }
        let bpm = Double(owner.bpmField.stringValue).flatMap { $0 > 20 ? $0 : nil } ?? 120
        let hit: () -> Bool = { [weak self] in
            guard let self, let link = self.owner.rytmLink else { return false }
            if let problem = link.playPad(pad, velocity: self.settings.velocity.current) { self.owner.say(problem); return false }
            self.owner.rytmPads.first { $0.track == pad }?.flash()
            return true
        }
        guard hit() else { return }
        // 1/16 notes at the clock tempo: app-generated notes, not the Rytm's RTRG engine.
        let timer = Timer(timeInterval: 60 / bpm / 4, repeats: true) { [weak self] timer in if !hit() { timer.invalidate(); self?.retrigTimers[pad] = nil } }
        RunLoop.main.add(timer, forMode: .common); retrigTimers[pad] = timer
        owner.say("RTRG \(rytmPadName(pad)): 1/16 at \(Int(bpm)) BPM while held (app retrig)")
    }

    // MARK: - Hints and locate

    /// First key legend bound to an action, e.g. "F" or "` + F".
    func keyTitle(_ action: RytmKeyAction) -> String? {
        settings.preset.bindings.first { $0.actionID == action.id && $0.gesture == .press }?.title
    }
    /// Views on the panel that a key stands for.
    private func controls() -> [(RytmKeyAction, NSView)] {
        var list: [(RytmKeyAction, NSView)] = owner.rytmPads.map { (.pad($0.track), $0) }
        list += owner.rytmPadModes.keys.compactMap { key in RytmPadMode(rawValue: key.tag).map { (.padMode($0), key) } }
        list += owner.rytmViewKeys.compactMap { key in RytmView(rawValue: key.tag).map { (.view($0), key) } }
        list += [(.play, owner.transportPlay), (.stop, owner.transportStop), (.hold(.record), owner.transportRecord),
                 (.tapTempo, owner.tapTempoKey), (.toggleCapture, captureKey), (.showReference, helpKey)]
        return list
    }
    private func showHints(_ flags: NSEvent.ModifierFlags) {
        let optionOnly = flags.intersection([.option, .command, .control, .shift]) == .option
        guard settings.preset.altHints, optionOnly, engine.isIdle, let container = owner.container else { return hideHints() }
        hints.frame = container.bounds
        if hints.superview == nil { container.addSubview(hints, positioned: .above, relativeTo: nil) }
        hints.hints = controls().compactMap { action, view in
            guard !view.isHidden, view.window != nil, let title = keyTitle(action) else { return nil }
            return (container.convert(view.bounds, from: view), title)
        }
        strip.keyHints = RytmKeyboardLayoutManager.trigKeys.map(rytmKeyName)
    }
    private func hideHints() {
        hints.hints = []
        if hints.ring == nil { hints.removeFromSuperview() }
        strip.keyHints = nil
    }
    /// Rings the control an action belongs to for 1.5 s (from the reference's Locate).
    /// - Returns: false when the action has no control on screen.
    @discardableResult func locate(_ action: RytmKeyAction) -> Bool {
        let target: RytmKeyAction
        switch action {
        case .funcPad(let pad): target = .pad(pad)
        case .selectTrack(let pad) where pad < 12: target = .pad(pad)
        case .padModeEdit(let mode): target = .padMode(mode)
        case .recordKey, .recordLive, .recordStep: target = .hold(.record)
        default: target = action
        }
        guard let container = owner.container, let view = controls().first(where: { $0.0 == target })?.1, !view.isHidden else { return false }
        hints.frame = container.bounds
        if hints.superview == nil { container.addSubview(hints, positioned: .above, relativeTo: nil) }
        hints.ring = container.convert(view.bounds, from: view)
        ringTimer?.invalidate()
        ringTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in self?.hints.ring = nil; self?.hideHints() }
        return true
    }

    // MARK: - Reference (⌘K) and preferences (⌘,)

    func showReference(settings showSettings: Bool) {
        guard let container = owner.container else { return }
        cancelHeld(reason: nil)
        let view = reference ?? RytmKeyboardReferenceView(controller: self)
        reference = view
        view.frame = container.bounds; view.autoresizingMask = [.width, .height]
        if view.superview == nil { container.addSubview(view, positioned: .above, relativeTo: nil) }
        view.show(tab: showSettings ? .settings : .guide)
    }
    /// - Returns: true when the reference was open.
    func dismissReference() -> Bool {
        guard let reference, reference.superview != nil else { return false }
        recording = nil
        reference.removeFromSuperview()
        return true
    }
    /// Installs changed bindings / timing in the engine (from the reference).
    func bindingsChanged() {
        cancelHeld(reason: nil)
        engine.bindings = settings.preset.bindings
        engine.timing = settings.preset.timing
    }
    /// Short description of the context the keyboard is in now, for the reference header.
    var contextDescription: String {
        var parts = [settings.capture ? (dispatcher.sequencerActive ? "Sequencer layer" : "Pad capture") : "Capture OFF (⌘ shortcuts only)"]
        parts.append("\(owner.rytmPadModes.mode.title)\(owner.rytmPadModes.editing ? " EDIT" : "") pads")
        parts.append("\(owner.rytmView.title) view")
        parts.append("editing \(rytmPadName(owner.editTrack))")
        parts.append("velocity \(settings.velocity.current)\(settings.velocity.fixed ? " FIX" : "")")
        return parts.joined(separator: " · ")
    }
}

// MARK: - The panel as performer

extension LaneControls: RytmKeyboardPerformer {
    var padMode: RytmPadMode { rytmPadModes.mode }
    var padEditing: Bool { rytmPadModes.editing }
    var currentView: RytmView { rytmView }
    var editTrack: Int { rytmPadModes.selectedTrack }
    /// Velocity pad hits send (keyboard and mouse alike).
    var rytmPadVelocity: UInt8 { rytmKeyboard?.settings.velocity.current ?? 100 }

    func padDown(_ pad: Int, velocity: UInt8?) { rytmPadPressed(pad, velocity: velocity) }
    func padUp(_ pad: Int) { rytmPadReleased(pad) }
    func toggleMute(_ track: Int) { toggleRytmMute(track) }
    func showMutePreselect(_ pads: Set<Int>) { rytmKeyboard?.showPreselect(pads) }
    func selectTrack(_ track: Int) { selectRytmEditTrack(track); rytmKeyboard?.refreshStrip() }
    func selectFXTrack() {
        showRytmView(.sampler)
        rytmSampler?.showPage(.fx)
        say("FX track: SOUND › FX. The Rytm's own FX track selection is not remote-controllable.")
    }
    func padModeKey(_ mode: RytmPadMode, hold: Bool) { applyRytmPadMode(key: mode, hold: hold) }
    func showView(_ view: RytmView) { showRytmView(view); rytmKeyboard?.showState() }
    func transport(_ key: RytmTransportKey, recordHeld: Bool) {
        for button in [transportPlay, transportContinue, transportStop, transportRecord] { button.state = .off }
        rytmTransportPressed(tag: key == .record ? 3 : key == .stop ? 2 : 0, recordHeld: recordHeld)
        updateTransportStatus()
    }
    func pressTapTempo() { tapTempoPressed() }
    func shiftChromatic(steps: Int, semitone: Bool) {
        let state = rytmPadModes
        state.chromaticBase = RytmChromatic.base(after: state.chromaticBase, steps: steps, semitone: semitone)
        showRytmMutes()
        say("CHRO \(RytmChromatic.name(state.chromaticBase))–\(RytmChromatic.name(state.chromaticBase + 11)) · octave \(RytmChromatic.octave(state.chromaticBase) + 1) of 4")
    }
    func sendPerformance(macro: Int, value: Int) -> String? {
        guard let link = rytmLink else { return "Rytm MIDI is not set up." }
        guard let channel = rytmPadModes.link.perfChannel else { return "PERF CHANNEL not read yet (or OFF in GLOBAL > MIDI CONFIG > CHANNELS): nothing sent." }
        return link.send(rytmPerformanceCC(channel: channel, macro: macro, value: value)) ? nil : "MIDI send failed. Refresh the Rytm connection."
    }
    func programChange(_ program: Int) -> String? {
        guard let link = rytmLink, link.globalReady, link.autoChannel < 16 else { return "AUTO CHANNEL not read yet: Program Change not sent." }
        return link.send(rytmProgramChange(channel: link.autoChannel, program: program)) ? nil : "MIDI send failed. Refresh the Rytm connection."
    }
    func retrig(pad: Int, on: Bool) { rytmKeyboard?.retrig(pad: pad, on: on) }
    func soundPage(step: Int) -> String {
        guard rytmView == .sampler, let sampler = rytmSampler else { return "Open SOUND (⌘2) to walk its parameter pages." }
        return sampler.keyboardStepPage(step)
    }
    func encoderInfo(_ index: Int) -> RytmEncoderInfo? { rytmSampler?.keyboardEncoder(index) }
    func adjustEncoder(_ index: Int, steps: Int, coarse: Bool) -> String {
        guard rytmView == .sampler, let sampler = rytmSampler else { return "Open SOUND (⌘2): the encoders turn its eight knobs." }
        return sampler.keyboardNudge(index, steps: steps, coarse: coarse)
    }
    func resetEncoder(_ index: Int) -> String {
        guard rytmView == .sampler, let sampler = rytmSampler else { return "Open SOUND (⌘2): the encoders turn its eight knobs." }
        return sampler.keyboardReset(index)
    }
    func say(_ text: String) { status.stringValue = panelPixelText(text) }
    func sequencerChanged() { rytmKeyboard?.refreshStrip() }
    func keyboardStateChanged() { rytmKeyboard?.showState() }
    func showReference(settings: Bool) { rytmKeyboard?.showReference(settings: settings) }
    func dismissOverlay() -> Bool { rytmKeyboard?.dismissReference() ?? false }
}
