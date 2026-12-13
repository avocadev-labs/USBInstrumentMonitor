import Cocoa

/// What a click on a Rytm pad does inside the PADS view.
enum RytmPadMode: Int, CaseIterable {
    case play, mute, chromatic, scene, performance
    var title: String { ["PLAY", "MUTE", "CHRO", "SCNE", "PERF"][rawValue] }
    var help: String {
        ["Click a pad to play it (note on the track's MIDI channel). Double-click, Shift-click or click the track name to edit that track (red pad = the track SAMPLER edits, also selected on the Rytm when it confirms).",
         "Click a pad to mute or unmute its track on the Rytm (CC 94).",
         "The 12 pads play the Rytm's active track chromatically (MIDI notes 12–59 on the AUTO channel, bottom left = lowest). Scroll over the pads: ±1 row (4 semitones), Shift ±1 semitone. Pad colour = octave: dark blue, violet, turquoise, yellow. Pick the track on the Rytm itself.",
         "Click a pad to see every parameter its scene locks; the active scene glows blue. Hold this key for SCENE EDIT (cyan pads). Nothing is sent.",
         "Click a pad to see every parameter its performance macro modulates; pads glow pink while pressed. Hold this key for PERF EDIT (green pads). Nothing is sent."][rawValue]
    }
    var macroKind: RytmMacroKind? { self == .scene ? .scene : self == .performance ? .performance : nil }
    /// SCENE and PERFORMANCE have an EDIT state, entered by holding their key as on the machine.
    var hasEdit: Bool { macroKind != nil }
}

/// The PADS state after a mode key: a short press opens that mode (leaving any EDIT); a hold on SCNE / PERF toggles its
/// EDIT state, like a long press of the Rytm's SCENE / PERFORMANCE key. A hold on the other keys is a press.
/// - Parameters:
///   - key: the mode key used.
///   - hold: true for a long press.
///   - mode: current mode; editing: current EDIT state.
/// - Returns: the next mode and EDIT state.
func rytmPadModeAfter(key: RytmPadMode, hold: Bool, mode: RytmPadMode, editing: Bool) -> (mode: RytmPadMode, editing: Bool) {
    guard hold, key.hasEdit else { return (key, false) }
    return (key, !(mode == key && editing))
}

/// A pad LED colour as the Rytm lights it, with a brightness 0–1 (pressure).
/// Green, cyan and pink are calibrated to IMG_7465.MOV (RYTM_PAD_LEDS.md); blue and the CHRO dark blue / violet / yellow
/// are not filmed yet (the CHRO three are the pad-modes draft colours, Backups/pre-pad-modes).
struct RytmPadLED: Equatable {
    let name: String
    let top: NSColor, bottom: NSColor
    var level = 1.0
    func at(_ level: Double) -> RytmPadLED { var led = self; led.level = level; return led }
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    /// Mute mode (unmuted track) and PERF EDIT.
    static let green = RytmPadLED(name: "green", top: rgb(0.25, 1, 0.38), bottom: rgb(0.04, 0.8, 0.16))
    /// The active scene.
    static let blue = RytmPadLED(name: "blue", top: rgb(0.35, 0.55, 1), bottom: rgb(0.12, 0.3, 0.95))
    /// SCENE EDIT and CHRO's middle octave (notes 36–47).
    static let cyan = RytmPadLED(name: "cyan", top: rgb(0.3, 1, 0.86), bottom: rgb(0, 0.8, 0.66))
    /// CHRO lowest octave (notes 12–23).
    static let darkBlue = RytmPadLED(name: "darkBlue", top: rgb(0.18, 0.28, 0.85).blended(withFraction: 0.25, of: .white)!, bottom: rgb(0.18, 0.28, 0.85))
    /// CHRO second octave (notes 24–35).
    static let violet = RytmPadLED(name: "violet", top: rgb(0.62, 0.36, 0.95).blended(withFraction: 0.25, of: .white)!, bottom: rgb(0.62, 0.36, 0.95))
    /// CHRO highest octave (notes 48–59).
    static let yellow = RytmPadLED(name: "yellow", top: rgb(1, 0.86, 0.22).blended(withFraction: 0.25, of: .white)!, bottom: rgb(1, 0.86, 0.22))
    /// A performance pad while pressed.
    static let pink = RytmPadLED(name: "pink", top: rgb(0.98, 0.45, 0.82), bottom: rgb(0.84, 0.3, 0.62))
    /// PLAY: the selected track (#C64533 / #A93730).
    static let red = RytmPadLED(name: "red", top: rgb(0.78, 0.27, 0.2), bottom: rgb(0.66, 0.22, 0.19))
}

/// LED of one pad in PLAY: like the machine, only the selected track (the one SOUND / SAMPLER edits) is red.
/// - Parameters: pad: 0–11; selected: the selected track.
/// - Returns: nil = unlit.
func rytmPlayLED(pad: Int, selected: Int) -> RytmPadLED? { pad == selected ? .red : nil }

/// LED of one pad in CHRO / SCNE / PERF (PLAY and MUTE are drawn from the mutes).
/// - Parameters:
///   - mode: PADS mode; editing: SCENE / PERF EDIT.
///   - pad: 0–11.
///   - activeScene: the Rytm's active scene from the kit, nil = not read.
///   - held: pad held down with the mouse, if any.
///   - pressure: live pressure 0–1 from the Rytm's performance CCs, nil = none.
///   - chromaticBase: CHRO note of the bottom-left pad.
/// - Returns: nil = unlit.
func rytmPadLED(mode: RytmPadMode, editing: Bool, pad: Int, activeScene: Int?, held: Int?, pressure: Double?,
                chromaticBase: Int = RytmChromatic.defaultBase) -> RytmPadLED? {
    switch mode {
    case .chromatic: return rytmChromaticLED(note: chromaticBase + pad)
    case .scene: return editing ? .cyan : pad == activeScene ? .blue : nil
    case .performance:
        if editing { return .green }
        if held == pad { return .pink }
        return pressure.flatMap { $0 > 0 ? RytmPadLED.pink.at(max(0.35, $0)) : nil }
    case .play, .mute: return nil
    }
}

/// CHRO note range: the AUTO channel transposes the active track only on notes 12–59 (48 chromatic variations, manual 8.6).
enum RytmChromatic {
    static let lowest = 12, highest = 59, defaultBase = 36
    /// One pad row, the step of the Rytm's ARROW UP / DOWN in CHRO.
    static let rowStep = 4
    /// Highest bottom-left note that still keeps all 12 pads inside the range.
    static let highestBase = highest - 11
    /// Bottom-left pad note after a scroll: ±1 row (4 semitones) per step, ±1 semitone with Shift, clamped so every pad stays playable.
    /// - Parameters: base: current bottom-left note; steps: wheel steps, up = positive; semitone: Shift held.
    /// - Returns: the new bottom-left note.
    static func base(after base: Int, steps: Int, semitone: Bool) -> Int {
        min(max(base + steps * (semitone ? 1 : rowStep), lowest), highestBase)
    }
    /// The machine's octave colour group of a note: 0 = lowest (12–23) … 3 = highest (48–59), clamped.
    static func octave(_ note: Int) -> Int { min(max((note - lowest) / 12, 0), 3) }
    /// Note name in Elektron's numbering (C0 = note 0, so 36 = C3).
    static func name(_ note: Int) -> String { ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"][note % 12] + "\(note / 12)" }
}

/// CHRO LED of the pad playing `note`, by octave as on the machine (manual 7.1.3): dark blue, violet, the calibrated
/// turquoise middle octave, yellow. The one place a per-note colour is chosen, so labels, notes and LEDs always agree;
/// a window straddling two octaves shows both colours.
/// - Parameter note: MIDI note 12–59.
/// - Returns: the pad LED.
func rytmChromaticLED(note: Int) -> RytmPadLED { [.darkBlue, .violet, .cyan, .yellow][RytmChromatic.octave(note)] }

/// CHRO scroll normalisation: a wheel notch is one step whatever its accelerated delta; a trackpad needs ~24 points of
/// travel per step. The result is capped at ±1 so a burst never queues several steps.
/// - Parameters: remainder: unspent scroll; delta: this event's delta, up = positive; precise: trackpad / smooth-scroll deltas.
/// - Returns: the new unspent scroll in steps.
func rytmChromaticScrollAccumulate(_ remainder: CGFloat, delta: CGFloat, precise: Bool) -> CGFloat {
    let step: CGFloat = precise ? delta / 24 : delta < 0 ? -1 : delta > 0 ? 1 : 0
    // A reversal drops what was banked the other way, so the first tick back always moves.
    let kept = remainder * step < 0 ? 0 : remainder
    return max(-1, min(1, kept + step))
}

/// Mode key that also reports a long press, like the Rytm's SCENE / PERFORMANCE keys. The hold fires while the key is still
/// down; the click that ends it is then swallowed by `consumeHold`.
final class RytmHoldKey: NSButton {
    static let holdTime: TimeInterval = 0.5
    var onHold: (() -> Void)?
    private var holdFired = false
    /// True once after a hold, so the action that ends the hold is ignored.
    func consumeHold() -> Bool { defer { holdFired = false }; return holdFired }
    override func mouseDown(with event: NSEvent) {
        holdFired = false
        // `.common` includes the event-tracking mode that `super.mouseDown` runs in until the button is released.
        let timer = Timer(timeInterval: Self.holdTime, repeats: false) { [weak self] _ in
            guard let self, self.isHighlighted else { return }
            self.holdFired = true; (self.cell as? HardwareKeyCell)?.held = true; self.onHold?()
        }
        RunLoop.main.add(timer, forMode: .common)
        super.mouseDown(with: event)
        timer.invalidate()
        (cell as? HardwareKeyCell)?.held = false
    }
}

/// Inspector geometry, in points.
enum RytmMacroMetrics {
    static let modeKeyWidth: CGFloat = 52, modeKeyHeight: CGFloat = 24
    /// Inspector below the pad grid (SCNE / PERF only).
    static let height: CGFloat = 236, gap: CGFloat = 8
    static let headerHeight: CGFloat = 56, rowHeight: CGFloat = 20
}

/// PADS view mode state; one per panel, the MIDI link made only when SCNE / PERF is first shown.
final class RytmPadsState {
    var mode = RytmPadMode(rawValue: monitorDefaults.object(forKey: "rytmPadMode") as? Int ?? RytmPadMode.mute.rawValue) ?? .mute {
        didSet { monitorDefaults.set(mode.rawValue, forKey: "rytmPadMode") }
    }
    /// SCENE EDIT / PERF EDIT (hold the mode key); never stored, the machine also starts outside EDIT.
    var editing = false
    /// PERF pad held with the mouse (lit pink until released).
    var held: Int?
    /// Inspected pad per kind.
    var selected: [RytmMacroKind: Int] = [.scene: 0, .performance: 0]
    /// Editing track, chosen only explicitly (Shift-click, track label, SAMPLER track key); the same key as the SAMPLER's
    /// track, so both views edit one track. Pad hits are triggers and never write it.
    var selectedTrack: Int {
        get { min(max(monitorDefaults.integer(forKey: "rytmSamplerTrack"), 0), 11) }
        set { monitorDefaults.set(newValue, forKey: "rytmSamplerTrack") }
    }
    /// CHRO: note of the bottom-left pad; pad n plays base + n.
    var chromaticBase: Int {
        get { min(max(monitorDefaults.object(forKey: "rytmChromaticBase") as? Int ?? RytmChromatic.defaultBase, RytmChromatic.lowest), RytmChromatic.highestBase) }
        set { monitorDefaults.set(newValue, forKey: "rytmChromaticBase") }
    }
    /// Unspent trackpad scroll toward the next CHRO step.
    var scrollRemainder: CGFloat = 0
    var keys: [NSButton] = []
    var overlays: [RytmPadMacroOverlay] = []
    let inspector = RytmMacroInspector()
    private var madeLink: RytmMacroLink?
    var link: RytmMacroLink { if let madeLink { return madeLink }; let made = RytmMacroLink(); madeLink = made; return made }
    var linkIfMade: RytmMacroLink? { madeLink }
}

/// Drawn over a pad in SCNE / PERF: lock-count badge and a white ring on the inspected pad. The pad's own LED shows the
/// machine's colours underneath; this never takes clicks.
final class RytmPadMacroOverlay: NSView {
    var count: Int? { didSet { needsDisplay = true } }
    var selected = false { didSet { needsDisplay = true } }
    /// The pad underneath is lit, so the count is drawn dark to stay readable.
    var lit = false { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let face = NSRect(x: 2, y: RytmMetrics.caption + 2, width: RytmMetrics.pad - 4, height: RytmMetrics.pad - 4)
        if selected {
            NSColor.white.setStroke()
            let ring = NSBezierPath(roundedRect: face.insetBy(dx: 1.5, dy: 1.5), xRadius: 10, yRadius: 10); ring.lineWidth = 3; ring.stroke()
        }
        guard let count else { return }
        // Big count in the pad centre: configured pads read at a glance, empty ones show a dim 0.
        let ink = lit ? NSColor(white: 0, alpha: count > 0 ? 0.78 : 0.3) : NSColor(white: 1, alpha: count > 0 ? 1 : 0.28)
        let text = NSAttributedString(string: "\(count)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .bold), .foregroundColor: ink])
        let size = text.size()
        text.draw(at: NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2))
    }
}

/// Horizontal value bar: the parameter's range, the track's base value (white tick), the change to the target
/// (green up / red down for PERF, cyan for SCNE) and, with live pressure, the current value filled bright.
func drawRytmMacroBar(_ row: RytmMacroAssignment, in rect: NSRect, pressure: Double?) {
    NSColor(white: 1, alpha: 0.1).setFill()
    NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
    guard let param = row.parameter?.param else { return }
    func x(_ fraction: Double) -> CGFloat { rect.minX + CGFloat(min(max(fraction, 0), 1)) * rect.width }
    if [.bipolar, .depth, .fineBipolar].contains(param.format) {
        NSColor(white: 1, alpha: 0.3).setFill(); NSRect(x: rect.midX - 0.5, y: rect.minY, width: 1, height: rect.height).fill()
    }
    let base = row.fraction(row.base), target = row.fraction(row.target)
    let up = (row.change ?? 0) >= 0
    let colour = row.kind == .scene ? RytmPadLED.cyan.top
        : up ? NSColor(srgbRed: 0.3, green: 0.95, blue: 0.25, alpha: 1) : NSColor(srgbRed: 1, green: 0.35, blue: 0.3, alpha: 1)
    if let target {
        let from = x(base ?? target), to = x(target)
        colour.withAlphaComponent(0.4).setFill()
        NSRect(x: min(from, to), y: rect.minY + 3, width: max(abs(to - from), 1), height: rect.height - 6).fill()
        if let pressure, let base, let live = row.fraction(row.value(pressure: pressure)) {
            colour.setFill()
            NSRect(x: min(x(base), x(live)), y: rect.minY + 3, width: max(abs(x(live) - x(base)), 1), height: rect.height - 6).fill()
        }
        colour.setFill(); NSRect(x: to - 1.5, y: rect.minY, width: 3, height: rect.height).fill()
    }
    if let base { NSColor.white.setFill(); NSRect(x: x(base) - 1, y: rect.minY - 2, width: 2, height: rect.height + 4).fill() }
}

/// Rows of the inspector, grouped by track; drawn as text so up to 48 rows stay light.
final class RytmMacroRowsView: NSView {
    var rows: [RytmMacroAssignment] = [] { didSet { frame.size.height = max(CGFloat(rows.count) * RytmMacroMetrics.rowHeight, 1); needsDisplay = true } }
    var pressure: Double? { didSet { needsDisplay = true } }
    /// SCENE / PERF EDIT: accent colour; adds the pool slot column and outlines the value an edit would change.
    var editAccent: NSColor? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    /// Width of the SLOT column the bar gives up in EDIT.
    static let slotWidth: CGFloat = 46
    static let columns: (track: CGFloat, parameter: CGFloat, base: CGFloat, change: CGFloat, target: CGFloat, live: CGFloat, bar: CGFloat) = (6, 118, 212, 284, 346, 410, 470)
    override func draw(_ dirtyRect: NSRect) {
        let c = Self.columns, height = RytmMacroMetrics.rowHeight
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium), bold = NSFont.systemFont(ofSize: 12, weight: .bold)
        func text(_ string: String, _ x: CGFloat, _ y: CGFloat, font: NSFont = mono, colour: NSColor = .white, width: CGFloat = 90) {
            NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: colour])
                .draw(with: NSRect(x: x, y: y + 3, width: width, height: height - 2), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        for (index, row) in rows.enumerated() {
            let y = CGFloat(index) * height
            let first = index == 0 || rows[index - 1].lock.track != row.lock.track
            if first && index > 0 { NSColor(white: 1, alpha: 0.18).setFill(); NSRect(x: 0, y: y, width: bounds.width, height: 1).fill() }
            if first {
                text(row.trackName, c.track, y, font: bold, width: 30)
                if let machine = row.machine { text(machine, c.track + 30, y, font: .systemFont(ofSize: 10), colour: .secondaryLabelColor, width: 80) }
            }
            text(row.parameterName, c.parameter, y, font: bold)
            text(row.display(row.base), c.base, y, colour: NSColor(white: 0.8, alpha: 1), width: 66)
            let changeColour: NSColor = row.change.map { $0 > 0 ? .systemGreen : $0 < 0 ? .systemRed : .secondaryLabelColor } ?? .secondaryLabelColor
            text(row.changeText, c.change, y, font: bold, colour: changeColour, width: 58)
            text(row.display(row.target), c.target, y, font: bold, width: 62)
            if row.kind == .performance { text(pressure.map { row.display(row.value(pressure: $0)) } ?? "–", c.live, y, colour: pressure == nil ? .tertiaryLabelColor : .white, width: 56) }
            if row.parameter == nil { text("raw \(row.lock.value)", c.live, y, colour: .systemOrange, width: 56) }
            var barX = c.bar
            if let accent = editAccent {
                text("#\(row.lock.slot + 1)", c.bar, y, colour: accent, width: Self.slotWidth)
                barX += Self.slotWidth
                // The stored value: the scene's locked value, or the macro's depth.
                let cell = row.kind == .scene ? NSRect(x: c.target - 4, y: y + 2, width: 60, height: height - 3) : NSRect(x: c.change - 4, y: y + 2, width: 56, height: height - 3)
                accent.withAlphaComponent(0.8).setStroke()
                let box = NSBezierPath(roundedRect: cell, xRadius: 3, yRadius: 3); box.lineWidth = 1; box.stroke()
            }
            drawRytmMacroBar(row, in: NSRect(x: barX, y: y + 5, width: bounds.width - barX - 8, height: height - 10), pressure: pressure)
        }
    }
}

/// SCNE / PERF inspector shown directly below the pad grid: title + summary, source line, column header, then every lock of
/// the selected pad grouped by track (scrolls only within those locks when there are more than fit).
final class RytmMacroInspector: NSView {
    let title = NSTextField(labelWithString: ""), summary = NSTextField(labelWithString: ""), source = NSTextField(labelWithString: "")
    let header = NSTextField(labelWithString: ""), message = NSTextField(wrappingLabelWithString: "")
    let rows = RytmMacroRowsView(frame: .zero)
    private let scroll = NSScrollView()
    private var columnLabels: [NSTextField] = []
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor; layer?.cornerRadius = 6
        appearance = NSAppearance(named: .darkAqua) // a dark screen in either finish
        title.font = panelFont(15); title.textColor = rytmWhite
        summary.font = .systemFont(ofSize: 12, weight: .semibold); summary.textColor = rytmWhite
        source.font = .systemFont(ofSize: 10); source.textColor = .secondaryLabelColor; source.lineBreakMode = .byTruncatingTail
        message.font = .systemFont(ofSize: 13, weight: .medium); message.textColor = NSColor(white: 0.75, alpha: 1); message.alignment = .center
        scroll.documentView = rows; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        let c = RytmMacroRowsView.columns
        for (label, x) in [("TRACK", c.track), ("PARAMETER", c.parameter), ("BASE", c.base), ("", c.change), ("", c.target), ("", c.live), ("CHANGE", c.bar)] {
            let field = NSTextField(labelWithString: label); field.font = .systemFont(ofSize: 9, weight: .bold); field.textColor = .secondaryLabelColor
            field.tag = Int(x); addSubview(field); columnLabels.append(field)
        }
        [title, summary, source, scroll, message].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let width = bounds.width, m = RytmMacroMetrics.self
        title.frame = NSRect(x: 8, y: 4, width: 150, height: 20)
        summary.frame = NSRect(x: 160, y: 6, width: width - 168, height: 18)
        source.frame = NSRect(x: 8, y: 24, width: width - 16, height: 14)
        for field in columnLabels { field.frame = NSRect(x: CGFloat(field.tag), y: 40, width: 120, height: 12) }
        scroll.frame = NSRect(x: 0, y: m.headerHeight, width: width, height: bounds.height - m.headerHeight - 4)
        rows.frame.size.width = scroll.contentSize.width
        message.frame = NSRect(x: 20, y: m.headerHeight + 20, width: width - 40, height: 60)
    }
    /// Column titles that depend on the kind, and the EDIT look: accent frame and title, SLOT column before the bar.
    /// - Parameters: kind: scene or performance; editing: SCENE / PERF EDIT.
    func setKind(_ kind: RytmMacroKind, editing: Bool) {
        let titles = kind == .scene ? ["SCENE Δ", "SCENE VALUE", ""] : ["DEPTH ±", "MAX PRESS", "LIVE"]
        for (field, text) in zip(columnLabels[3...5], titles) { field.stringValue = text }
        let accent: NSColor? = editing ? (kind == .scene ? RytmPadLED.cyan.top : RytmPadLED.green.top) : nil
        columnLabels[6].stringValue = editing ? "SLOT     CHANGE" : "CHANGE"
        rows.editAccent = accent
        title.textColor = accent ?? rytmWhite
        layer?.borderWidth = editing ? 1.5 : 0
        layer?.borderColor = accent?.cgColor
    }
    /// Shows rows, or a message instead of them (empty pad, waiting, unreadable layout).
    func show(rows newRows: [RytmMacroAssignment], message text: String?) {
        rows.rows = newRows
        message.stringValue = text ?? ""; message.isHidden = text == nil
        scroll.isHidden = text != nil
        columnLabels.forEach { $0.isHidden = text != nil }
        needsLayout = true
    }
}

extension LaneControls {
    /// The five PADS mode keys; run once from `adoptRytmLook`.
    func buildRytmPadModes(in view: NSView) {
        for mode in RytmPadMode.allCases {
            let key: NSButton
            if mode.hasEdit {
                let hold = styleHardwareKey(RytmHoldKey(title: mode.title, target: self, action: #selector(rytmPadModeClicked(_:))), family: .mode, light: rytmWhite)
                hold.onHold = { [weak self] in self?.applyRytmPadMode(key: mode, hold: true) }
                key = hold
            } else { key = panelKey(title: mode.title, action: #selector(rytmPadModeClicked(_:)), family: .mode, light: rytmWhite) }
            key.setButtonType(.momentaryPushIn); key.tag = mode.rawValue; key.toolTip = mode.help
            view.addSubview(key); rytmPadModes.keys.append(key)
        }
        view.addSubview(rytmPadModes.inspector)
    }
    @objc func rytmPadModeClicked(_ sender: NSButton) {
        guard let mode = RytmPadMode(rawValue: sender.tag), (sender as? RytmHoldKey)?.consumeHold() != true else { return }
        applyRytmPadMode(key: mode, hold: false)
    }
    /// A mode key press or hold (see `rytmPadModeAfter`).
    func applyRytmPadMode(key: RytmPadMode, hold: Bool) {
        let state = rytmPadModes
        (state.mode, state.editing) = rytmPadModeAfter(key: key, hold: hold, mode: state.mode, editing: state.editing)
        state.held = nil
        let edit = state.editing ? "\(state.mode == .scene ? "SCENE" : "PERF") EDIT: pads show what each \(state.mode == .scene ? "scene" : "macro") locks; set locks on the Rytm. Hold the key again to leave EDIT." : nil
        status.stringValue = panelPixelText(edit ?? state.mode.help)
        layoutRytm(); showRytmMutes()
    }
    /// Pad click (or pad key), by mode.
    /// - Parameters: track: pad 0–11; velocity: nil = the app pad velocity (`rytmPadVelocity`).
    func rytmPadPressed(_ track: Int, velocity: UInt8? = nil) {
        switch rytmPadModes.mode {
        case .mute: toggleRytmMute(track)
        case .play:
            guard let link = rytmLink else { return }
            // The note goes out first; the flash and the AUTO CUE route come after, off the latency path.
            // Playing never moves the editing track (the red pad): that takes Shift-click or the track label.
            var problem = link.padBlocker(track)
            if problem == nil, !link.pressPad(track, channel: link.channels[track], note: 36, velocity: velocity ?? rytmPadVelocity) { problem = "MIDI send failed. Refresh the Rytm connection." }
            if problem == nil { rytmPads.first { $0.track == track }?.flash() }
            autoCueRytm(track: track)
            status.stringValue = panelPixelText(problem ?? "\(rytmPadName(track)) played, editing \(rytmPadName(rytmPadModes.selectedTrack))")
        case .chromatic: playRytmChromatic(pad: track, velocity: velocity ?? rytmPadVelocity)
        case .scene, .performance:
            guard let kind = rytmPadModes.mode.macroKind else { return }
            rytmPadModes.selected[kind] = track
            if kind == .performance { rytmPadModes.held = track }
            showRytmMacros()
        }
    }
    /// Makes `track` the editing track (double-click, Shift-click or track label): the red PLAY pad, the red label and the
    /// SAMPLER's track, then asks the Rytm to select it too. Only an explicit selection gets here; pad hits never do.
    func selectRytmEditTrack(_ track: Int) {
        showRytmEditTrack(track)
        // The status says "selected on the Rytm" only after the link's read-back confirms it (`statusChanged`).
        let sent = rytmLink?.selectTrack(track) == true
        let note = sent ? "selecting it on the Rytm…"
            : rytmLink?.machineTrack == track ? "also selected on the Rytm"
            : rytmLink?.trackWriteDisabled == true ? "pick it on the Rytm too (the Rytm did not take a remote selection)"
            : "Rytm not synced (settings not read yet)"
        status.stringValue = panelPixelText("Editing \(rytmPadName(track)), \(note)")
    }
    /// The Rytm's own selected track changed (picked on the machine): follow it without writing anything back.
    func rytmMachineTrackChanged(_ track: Int) {
        guard track != rytmPadModes.selectedTrack else { return }
        showRytmEditTrack(track)
        status.stringValue = panelPixelText("Editing \(rytmPadName(track)), selected on the Rytm")
    }
    private func showRytmEditTrack(_ track: Int) {
        rytmPadModes.selectedTrack = track
        rytmSampler?.select(track: track)
        showRytmMutes()
    }
    /// Mouse up on a pad: its held note ends (as on the hardware pad), and a held PERF pad goes dark again.
    func rytmPadReleased(_ track: Int) {
        rytmLink?.releasePad(track)
        guard rytmPadModes.held == track else { return }
        rytmPadModes.held = nil
        showRytmMacroLEDs()
    }
    /// Option- / right-click: monitor the voice.
    func rytmPadAltPressed(_ track: Int) { selectRytmTrack(track) }
    /// One chromatic note on the AUTO channel, held until the pad is released. The Rytm transposes only there (notes 12–59 =
    /// the active track's 48 chromatic variations, manual 8.6); a note on a track channel just fires the sound at its default pitch.
    /// - Parameters: pad: pad 0–11, bottom left = lowest semitone (the range base); velocity: 1–127.
    func playRytmChromatic(pad semitone: Int, velocity: UInt8 = 100) {
        guard let link = rytmLink, link.globalReady, link.autoChannel < 16 else {
            status.stringValue = panelPixelText("CHRO needs the Rytm AUTO CHANNEL (GLOBAL > MIDI CONFIG > CHANNELS).")
            return
        }
        let channel = link.autoChannel, note = rytmPadModes.chromaticBase + semitone
        guard link.pressPad(semitone, channel: channel, note: UInt8(note), velocity: velocity) else { status.stringValue = "MIDI send failed. Refresh the Rytm connection."; return }
        status.stringValue = panelPixelText("CHRO active track \(RytmChromatic.name(note)) (note \(note), auto ch \(channel + 1))")
    }
    /// Scroll over a pad. In CHRO it moves the playable range (up/down = ±1 row of 4, Shift = ±1); other modes ignore it.
    /// Always swallowed in CHRO so nothing behind the grid scrolls. A note already held keeps its pitch and still gets its
    /// own note off (`RytmNoteGate` remembers it per pad).
    /// - Returns: true when CHRO used the event.
    func rytmPadsScrolled(_ event: NSEvent) -> Bool {
        guard rytmPadModes.mode == .chromatic else { return false }
        let state = rytmPadModes
        if event.phase.contains(.began) { state.scrollRemainder = 0 }
        guard event.momentumPhase.isEmpty else { return true }
        // Shift turns a wheel into a horizontal scroll; up = positive whatever the natural-scrolling setting.
        var delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        if event.isDirectionInvertedFromDevice { delta = -delta }
        state.scrollRemainder = rytmChromaticScrollAccumulate(state.scrollRemainder, delta: delta, precise: event.hasPreciseScrollingDeltas)
        // At most one step per event, so a fast flick or an accelerated wheel moves one row per tick, never several at once.
        let steps = max(-1, min(1, Int(state.scrollRemainder)))
        guard steps != 0 else { return true }
        state.scrollRemainder -= CGFloat(steps)
        let base = RytmChromatic.base(after: state.chromaticBase, steps: steps, semitone: event.modifierFlags.contains(.shift))
        // Pushing past either end must not bank scroll that would fire later when reversing.
        guard base != state.chromaticBase else { state.scrollRemainder = 0; return true }
        state.chromaticBase = base
        showRytmMutes()
        return true
    }
    /// CHRO pads: note label and LED per pad, and the range readout in the row beside the mode keys.
    /// - Parameter ring: pad → monitored-voice ring.
    func showRytmChromatic(ring: (RytmPad) -> Bool) {
        let base = rytmPadModes.chromaticBase
        for pad in rytmPads {
            let note = base + pad.track
            pad.show(led: rytmChromaticLED(note: note), ring: ring(pad))
            pad.showLabel(RytmChromatic.name(note))
            pad.toolTip = "Plays the active track at \(RytmChromatic.name(note)) (note \(note), AUTO channel). Scroll: ±1 row (4 semitones), Shift-scroll: ±1 semitone."
        }
        channelLabel.stringValue = panelPixelText("CHRO \(RytmChromatic.name(base))–\(RytmChromatic.name(base + 11)) · notes \(base)–\(base + 11) of \(RytmChromatic.lowest)–\(RytmChromatic.highest)")
    }
    /// Mode keys in the row above the pad grid, and the inspector below it. Called from `layoutRytm`.
    /// - Returns: extra height the PADS view needs below the grid.
    func layoutRytmPadModes(gridBottom: CGFloat, panelHeight: CGFloat) {
        let m = PanelMetrics.self, r = RytmMacroMetrics.self, pads = rytmView == .pads
        for key in rytmPadModes.keys {
            key.isHidden = !pads
            key.frame = panelRect(m.margin + CGFloat(key.tag) * (r.modeKeyWidth + 4), 58, r.modeKeyWidth, r.modeKeyHeight, panelHeight: panelHeight)
            key.state = .off
            let active = key.tag == rytmPadModes.mode.rawValue
            setOctaLit(key, active)
            // EDIT: an LED in the mode's edit colour on its key.
            let led: NSColor? = active && rytmPadModes.editing ? (rytmPadModes.mode == .scene ? RytmPadLED.cyan.top : RytmPadLED.green.top) : nil
            if let cell = key.cell as? HardwareKeyCell, cell.ledColor != led { cell.ledColor = led; key.needsDisplay = true }
        }
        let inspecting = pads && rytmPadModes.mode.macroKind != nil
        rytmPadModes.inspector.isHidden = !inspecting
        // The keyboard's SEQUENCER trig strip, when shown, sits between the pads and the inspector.
        rytmKeyboard?.layoutStrip(gridBottom: gridBottom, panelHeight: panelHeight)
        let stripHeight = rytmKeyboard?.stripHeight ?? 0
        rytmPadModes.inspector.frame = panelRect(m.margin, gridBottom + r.gap + stripHeight, m.width - 2 * m.margin, r.height, panelHeight: panelHeight)
        if inspecting {
            let link = rytmPadModes.link
            link.changed = { [weak self] in self?.showRytmMacros() }
            link.pressureChanged = { [weak self] in self?.showRytmMacroPressure() }
            link.setActive(true)
        } else { rytmPadModes.linkIfMade?.setActive(false) }
        if rytmPadModes.overlays.isEmpty {
            for pad in rytmPads {
                let overlay = RytmPadMacroOverlay(frame: pad.bounds); overlay.autoresizingMask = [.width, .height]
                pad.addSubview(overlay); rytmPadModes.overlays.append(overlay)
            }
        }
        rytmPadModes.overlays.forEach { $0.isHidden = !inspecting }
    }
    /// Extra PADS height for the inspector and the keyboard's trig strip.
    var rytmPadModesExtraHeight: CGFloat {
        (rytmPadModes.mode.macroKind != nil ? RytmMacroMetrics.gap + RytmMacroMetrics.height : 0) + (rytmKeyboard?.stripHeight ?? 0)
    }
    /// Pad badges + inspector from the last kit read. Nothing here is guessed: no kit, no rows.
    func showRytmMacros() {
        guard let kind = rytmPadModes.mode.macroKind, rytmView == .pads else { return }
        let state = rytmPadModes, inspector = state.inspector, pad = state.selected[kind] ?? 0
        let link = state.link
        inspector.setKind(kind, editing: state.editing)
        let active = kind == .scene ? link.kit.flatMap(rytmActiveScene) : nil
        let tag = state.editing ? " EDIT" : active == pad ? " ACTIVE" : ""
        inspector.title.stringValue = panelPixelText("\(kind.short) \(pad + 1)\(tag)")
        func noData(_ text: String, summary: String = "") {
            state.overlays.forEach { $0.count = nil }
            inspector.summary.stringValue = summary; inspector.source.stringValue = ""
            inspector.show(rows: [], message: text)
        }
        showRytmMacroLEDs()
        for item in rytmPads { item.toolTip = "Click to inspect \(kind.short) \(item.track + 1) (nothing is sent; the Rytm's own pad press selects or plays it). Option-click monitors the voice." }
        guard rytmPower.phase.playable, link.connected else { return noData("RYTM OFFLINE: connect the Rytm by USB to read its Scene and Performance locks.") }
        guard let kit = link.kit else { return noData("Reading the current kit from the Rytm…") }
        let kitName = String(decoding: kit[4..<20].prefix { $0 != 0 }, as: UTF8.self)
        let age = Int(Date.timeIntervalSinceReferenceDate - link.kitReadAt)
        switch rytmMacroPool(kit: kit, kind: kind) {
        case .unreadable(let reason):
            noData("Cannot read \(kind.short) locks from this kit, so none are shown.\n\(reason)")
        case .locks(let locks):
            let counts = rytmMacroCounts(locks)
            for (index, overlay) in state.overlays.enumerated() { overlay.count = counts[index] }
            let rows = rytmMacroAssignments(locks, pad: pad, kind: kind, kit: kit)
            var tracks: [String] = []
            for row in rows where tracks.last != row.trackName { tracks.append(row.trackName) }
            let pool = state.editing ? "kit pool \(locks.count)/48 used, \(RytmMacroLayout.entries - locks.count) free" : "kit pool \(locks.count)/48"
            inspector.summary.stringValue = (rows.isEmpty ? "No locks" :
                "\(rows.count) lock\(rows.count == 1 ? "" : "s") on \(tracks.count) track\(tracks.count == 1 ? "" : "s"): \(tracks.joined(separator: ", "))") + "   ·   " + pool
            let pressureNote = kind == .scene ? "Scene values are absolute; Δ = scene value − track value."
                : link.perfChannel == nil ? (link.globalRead ? "PERF CHANNEL is OFF on the Rytm: no live pressure, MAX PRESS shown." : "Reading PERF CHANNEL…")
                : "Live pressure from CC \(RytmMacroLink.perfCCs[pad]) on ch \(Int(link.perfChannel ?? 0) + 1)."
            let sceneNote = kind == .scene ? (active.map { "Active scene on the Rytm: \($0 + 1) (blue). " } ?? "Active scene not read. ") : ""
            inspector.source.stringValue = state.editing
                ? "READ-ONLY EDIT VIEW: lock on the Rytm (hold \(kind == .scene ? "SCENE" : "PERFORMANCE"), press the pad, turn a knob); changes appear here within 1.5 s. Writing locks from the Mac would need a kit dump send, which this app never does."
                : "Kit \"\(kitName)\" work buffer, read \(age) s ago. \(sceneNote)\(pressureNote) Pool layout per libanalogrytm, check RYTM_MACROS.md."
            inspector.show(rows: rows, message: rows.isEmpty ? "\(kind.short) \(pad + 1) has no locks in this kit." : nil)
            showRytmMacroPressure()
        }
    }
    /// Pad LEDs in SCNE / PERF from the mode, EDIT, the kit's active scene, the held pad and live pressure; rings the inspected pad.
    func showRytmMacroLEDs() {
        let state = rytmPadModes
        guard let kind = state.mode.macroKind else { return }
        let link = state.linkIfMade, active = link?.kit.flatMap(rytmActiveScene), inspected = state.selected[kind] ?? 0
        for (pad, overlay) in zip(rytmPads, state.overlays) {
            let led = rytmPadLED(mode: state.mode, editing: state.editing, pad: pad.track, activeScene: active, held: state.held, pressure: link?.livePressure(pad: pad.track))
            pad.show(led: led, ring: false)
            overlay.lit = led != nil; overlay.selected = pad.track == inspected
        }
    }
    /// Redraws only the pressure-dependent parts (pad LEDs, LIVE column, bars).
    func showRytmMacroPressure() {
        guard rytmPadModes.mode == .performance, let link = rytmPadModes.linkIfMade else { rytmPadModes.inspector.rows.pressure = nil; return }
        showRytmMacroLEDs()
        rytmPadModes.inspector.rows.pressure = link.livePressure(pad: rytmPadModes.selected[.performance] ?? 0)
        // Pressure that stops arriving fades back to rest after the hold time.
        DispatchQueue.main.asyncAfter(deadline: .now() + RytmMacroLink.pressureHold + 0.05) { [weak self] in
            guard let self, self.rytmPadModes.mode == .performance else { return }
            self.showRytmMacroLEDs()
            if link.livePressure(pad: self.rytmPadModes.selected[.performance] ?? 0) == nil { self.rytmPadModes.inspector.rows.pressure = nil }
        }
    }
}

/// Hardware LED table and mode-key transitions; sends no MIDI.
/// - Returns: the PASS line.
func rytmPadEditSelfTest() -> String {
    func led(_ mode: RytmPadMode, _ editing: Bool, pad: Int = 0, active: Int? = nil, held: Int? = nil, pressure: Double? = nil) -> String {
        rytmPadLED(mode: mode, editing: editing, pad: pad, activeScene: active, held: held, pressure: pressure)?.name ?? "off"
    }
    precondition(led(.scene, false, pad: 3, active: 3) == "blue" && led(.scene, false, pad: 2, active: 3) == "off" && led(.scene, false) == "off", "SCNE: only the active scene is blue")
    precondition((0..<12).allSatisfy { led(.scene, true, pad: $0, active: 3) == "cyan" }, "SCENE EDIT: every pad cyan")
    precondition(led(.performance, false, pad: 5) == "off" && led(.performance, false, pad: 5, held: 5) == "pink" && led(.performance, false, pad: 4, held: 5) == "off", "PERF: unlit, pink while held")
    precondition(rytmPadLED(mode: .performance, editing: false, pad: 0, activeScene: nil, held: nil, pressure: 0.1)?.level == 0.35 && led(.performance, false, pressure: 0) == "off", "PERF: live pressure lights pink, at least 35 %")
    precondition((0..<12).allSatisfy { led(.performance, true, pad: $0, held: 1, pressure: 1) == "green" }, "PERF EDIT: every pad green, like mute mode")
    precondition((0..<12).filter { rytmPlayLED(pad: $0, selected: 6)?.name == "red" } == [6], "PLAY: only the selected track is red")
    precondition(RytmPadLED.green == RytmPadLED.green.at(1) && led(.chromatic, false) == "cyan" && led(.mute, false) == "off", "CHRO middle octave cyan; MUTE drawn from mutes")
    let octaves = [12, 23, 24, 35, 36, 47, 48, 59].map { rytmChromaticLED(note: $0).name }
    precondition(octaves == ["darkBlue", "darkBlue", "violet", "violet", "cyan", "cyan", "yellow", "yellow"], "CHRO octave colours: dark blue, violet, turquoise, yellow")
    let straddle = (0..<12).map { rytmPadLED(mode: .chromatic, editing: false, pad: $0, activeScene: nil, held: nil, pressure: nil, chromaticBase: 30)?.name ?? "off" }
    precondition(straddle == Array(repeating: "violet", count: 6) + Array(repeating: "cyan", count: 6), "CHRO: each pad coloured by its own note")
    let shift = { (base: Int, steps: Int, semitone: Bool) in RytmChromatic.base(after: base, steps: steps, semitone: semitone) }
    precondition(shift(36, -1, false) == 32 && shift(36, 1, false) == 40 && shift(36, 1, true) == 37 && shift(36, -1, true) == 35, "CHRO scroll: ±4 (one row), Shift ±1")
    precondition(shift(14, -1, false) == 12 && shift(46, 1, false) == 48 && shift(48, 1, true) == 48 && shift(12, -3, false) == 12, "CHRO range stays inside notes 12–59")
    let accumulate = { (remainder: CGFloat, delta: CGFloat, precise: Bool) in rytmChromaticScrollAccumulate(remainder, delta: delta, precise: precise) }
    precondition(accumulate(0, 9, false) == 1 && accumulate(0, -0.1, false) == -1, "CHRO wheel: one notch = one step whatever its delta")
    precondition(accumulate(0, 200, true) == 1 && accumulate(0, 12, true) == 0.5, "CHRO trackpad: 24 pt per step, a flick capped at one")
    precondition(accumulate(0.9, -12, true) == -0.5, "CHRO: reversing drops the banked scroll")
    precondition(RytmChromatic.name(36) == "C3" && RytmChromatic.name(59) == "B4" && RytmChromatic.name(13) == "C#1", "CHRO note names, C0 = 0")
    let after = { (key: RytmPadMode, hold: Bool, mode: RytmPadMode, editing: Bool) in rytmPadModeAfter(key: key, hold: hold, mode: mode, editing: editing) }
    precondition(after(.scene, true, .mute, false) == (.scene, true) && after(.scene, true, .scene, true) == (.scene, false), "hold SCNE enters, hold again leaves SCENE EDIT")
    precondition(after(.performance, true, .scene, true) == (.performance, true) && after(.scene, false, .scene, true) == (.scene, false), "hold PERF from SCENE EDIT = PERF EDIT; a press leaves EDIT")
    precondition(after(.mute, true, .scene, true) == (.mute, false) && after(.chromatic, false, .performance, true) == (.chromatic, false), "other keys have no EDIT")
    // Hold key: no hold fired = the click counts; one swallowed click after a hold.
    let key = RytmHoldKey(title: "SCNE", target: nil, action: nil)
    precondition(key.consumeHold() == false, "a plain click is not swallowed")
    return "PASS: Rytm PADS EDIT: SCNE blue active / EDIT cyan, PERF pink held / EDIT green, CHRO 4 octave colours + row/semitone scroll 12–59, PLAY one red selected pad, hold SCNE/PERF toggles EDIT"
}
