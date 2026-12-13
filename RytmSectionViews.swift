import Cocoa

/// SECTIONS geometry, in points: every open section has the same body height, so the stack reads as one rack.
enum RytmSectionMetrics {
    static let headerHeight: CGFloat = 26, bodyHeight: CGFloat = 84, gap: CGFloat = 4
    static let toggleWidth: CGFloat = 26, openWidth: CGFloat = 56
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// One section: a header (open / close key, title, live summary, OPEN key) and, when open, its knobs or its facts.
/// Click selects, double-click opens the focused view.
final class RytmSectionStrip: NSView {
    let section: RytmSection
    var onSelect: (() -> Void)?
    var onFocus: (() -> Void)?
    var onToggle: (() -> Void)?
    /// A knob was turned: its control and the new value.
    var onTurn: ((RytmSectionControl, Int) -> Void)?
    private(set) var knobs: [RytmKnob] = []
    private var controls: [RytmSectionControl?] = []
    private var toggleKey: NSButton!, openKey: NSButton!
    private let titleLabel = NSTextField(labelWithString: ""), summary = NSTextField(labelWithString: "")
    private let facts = NSTextField(wrappingLabelWithString: "")
    var expanded = false { didSet { layoutBody() } }
    var selected = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    /// Height for the current open / closed state.
    var preferredHeight: CGFloat { RytmSectionMetrics.headerHeight + (expanded ? RytmSectionMetrics.bodyHeight : 0) }

    init(section: RytmSection, width: CGFloat) {
        self.section = section
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: RytmSectionMetrics.headerHeight))
        let m = RytmSectionMetrics.self
        toggleKey = rytmPanelKey("", target: self, action: #selector(toggleClicked), size: 13)
        toggleKey.frame = NSRect(x: 0, y: 1, width: m.toggleWidth, height: m.headerHeight - 2)
        toggleKey.toolTip = "Open or close this section (Space)."
        openKey = rytmPanelKey("OPEN", target: self, action: #selector(openClicked), size: 9)
        openKey.frame = NSRect(x: width - m.openWidth, y: 1, width: m.openWidth, height: m.headerHeight - 2)
        openKey.toolTip = "Open the section in its focused view (double-click or Return)."
        titleLabel.stringValue = panelPixelText(section.title); titleLabel.font = panelFont(11)
        titleLabel.frame = NSRect(x: m.toggleWidth + 8, y: 6, width: 120, height: 16)
        summary.font = panelFont(9); summary.lineBreakMode = .byTruncatingTail
        summary.frame = NSRect(x: m.toggleWidth + 132, y: 7, width: width - m.toggleWidth - 140 - m.openWidth, height: 14)
        facts.font = panelFont(9); facts.frame = NSRect(x: m.toggleWidth + 8, y: m.headerHeight + 6, width: width - m.toggleWidth - 16, height: m.bodyHeight - 12)
        for field in [titleLabel, summary, facts] { field.isSelectable = false; field.textColor = .secondaryLabelColor }
        [toggleKey, titleLabel, summary, openKey, facts].forEach(addSubview)
        let knobWidth = width / 8
        for index in 0..<8 {
            let knob = RytmKnob()
            knob.frame = NSRect(x: CGFloat(index) * knobWidth, y: m.headerHeight + 2, width: knobWidth, height: m.bodyHeight - 4)
            knob.onChange = { [weak self] value in
                guard let self, index < self.controls.count, let control = self.controls[index] else { return }
                self.onTurn?(control, value)
            }
            addSubview(knob); knobs.append(knob)
        }
        layoutBody()
    }
    required init?(coder: NSCoder) { nil }

    /// Shows the section's controls with their read-back values and its one-line summary / facts.
    /// - Parameters: controls: from `RytmSection.controls`; values: value and source per control; enabled: per control;
    ///   summary: header text; facts: body text for sections without knobs.
    func show(controls: [RytmSectionControl?], values: [(value: Int?, source: RytmValueSource)?], enabled: [Bool], summary text: String, facts body: String) {
        self.controls = controls
        for (index, knob) in knobs.enumerated() {
            let inRange = index < controls.count
            let control = inRange ? controls[index] : nil, shown = inRange ? values[index] : nil
            knob.param = control?.param
            knob.value = shown?.value; knob.source = shown?.source ?? .unknown
            knob.enabled = inRange && enabled[index]
            knob.toolTip = control.map { "\($0.param.name): \(rytmMIDIAddress($0.param).replacingOccurrences(of: "\n", with: " · "))\($0.fxTrack ? " on the FX channel" : "")." }
        }
        summary.stringValue = panelPixelText(text)
        facts.stringValue = panelPixelText(body)
        layoutBody()
    }
    private func layoutBody() {
        // A section shorter than eight knobs hides the rest; SYNTH keeps a machine's unused slots as empty dials.
        let hasKnobs = controls.contains { $0 != nil }
        for (index, knob) in knobs.enumerated() { knob.isHidden = !expanded || !hasKnobs || index >= controls.count }
        facts.isHidden = !expanded || hasKnobs
        toggleKey.title = expanded ? "−" : "+" // the pixel font has no triangles
        setOctaLit(openKey, false)
        setFrameSize(NSSize(width: frame.width, height: preferredHeight))
    }
    @objc private func toggleClicked() { toggleKey.state = .off; onSelect?(); onToggle?() }
    @objc private func openClicked() { openKey.state = .off; onSelect?(); onFocus?() }
    override func mouseDown(with event: NSEvent) {
        onSelect?()
        if event.clickCount == 2 { onFocus?() }
    }
    override func draw(_ dirtyRect: NSRect) {
        let header = NSRect(x: 0, y: 0, width: bounds.width, height: RytmSectionMetrics.headerHeight)
        RytmFinish.current.ink.withAlphaComponent(0.06).setFill(); NSBezierPath(roundedRect: header, xRadius: 3, yRadius: 3).fill()
        guard selected else { return }
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        rytmWhite.withAlphaComponent(0.7).setStroke(); ring.lineWidth = 1; ring.stroke()
    }
}

/// SOUND › SECTIONS: the ten sections stacked, each open or closed on its own, scrolled when they do not fit.
/// Values come from and go to the shared `RytmSamplerLink`. Keys while it has focus: ↑ / ↓ select, Space opens or
/// closes, Return opens the focused view (the keyboard-capture layer, when on, keeps its own arrow bindings).
final class RytmSectionStack: NSView {
    private let link: RytmSamplerLink
    /// Open a section's focused view.
    var onFocus: ((RytmSection) -> Void)?
    /// Status line text (a refused edit).
    var onStatus: ((String) -> Void)?
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private(set) var strips: [RytmSectionStrip] = []
    private var track = 0
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(link: RytmSamplerLink, frame: NSRect) {
        self.link = link
        super.init(frame: frame)
        scroll.frame = bounds; scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.autohidesScrollers = true
        scroll.documentView = document; addSubview(scroll)
        let width = bounds.width - 14 // room for the scroller
        let expanded = RytmSectionStore.expanded
        strips = RytmSection.allCases.map { section in
            let strip = RytmSectionStrip(section: section, width: width)
            strip.expanded = expanded.contains(section)
            strip.onSelect = { [weak self] in self?.select(section) }
            strip.onFocus = { [weak self] in self?.onFocus?(section) }
            strip.onToggle = { [weak self] in self?.toggle(section) }
            strip.onTurn = { [weak self] control, value in self?.turn(control, value) }
            document.addSubview(strip)
            return strip
        }
        select(RytmSectionStore.selected)
    }
    required init?(coder: NSCoder) { nil }

    /// Re-reads every section for `track` from the link.
    func refresh(track newTrack: Int) {
        track = newTrack
        let machine = link.machine(track: track)
        for strip in strips {
            let controls = strip.section.controls(machine: machine, track: track)
            let values = controls.map { $0.map { link.value($0.param, track: trackIndex($0)) } }
            let enabled = controls.map { control in control.map { link.blocker(track: trackIndex($0)) == nil && $0.param.verified } ?? false }
            strip.show(controls: controls, values: values, enabled: enabled, summary: summary(strip.section, machine: machine), facts: facts(strip.section))
        }
        layoutStrips()
    }
    private func trackIndex(_ control: RytmSectionControl) -> Int { control.fxTrack ? rytmFXTrack : track }
    private func turn(_ control: RytmSectionControl, _ value: Int) {
        if let problem = link.set(control.param, track: trackIndex(control), value: value) { onStatus?(problem) }
    }
    private func layoutStrips() {
        var y: CGFloat = 0
        for strip in strips { strip.frame.origin = NSPoint(x: 0, y: y); y += strip.preferredHeight + RytmSectionMetrics.gap }
        document.frame = NSRect(x: 0, y: 0, width: bounds.width - 14, height: max(y, scroll.contentSize.height))
    }
    func select(_ section: RytmSection) {
        RytmSectionStore.selected = section
        for strip in strips { strip.selected = strip.section == section }
        window?.makeFirstResponder(self)
        if strips.indices.contains(section.rawValue) { document.scrollToVisible(strips[section.rawValue].frame) }
    }
    func toggle(_ section: RytmSection) {
        // One strip per section, in `allCases` order.
        let strip = strips[section.rawValue]
        strip.expanded.toggle()
        var expanded = RytmSectionStore.expanded
        if strip.expanded { expanded.insert(section) } else { expanded.remove(section) }
        RytmSectionStore.expanded = expanded
        layoutStrips(); document.scrollToVisible(strip.frame)
    }
    /// Opens or closes every section (offscreen renders).
    func setAllExpanded(_ open: Bool) {
        strips.forEach { $0.expanded = open }
        RytmSectionStore.expanded = open ? Set(RytmSection.allCases) : []
        layoutStrips()
    }
    override func keyDown(with event: NSEvent) {
        let selected = RytmSectionStore.selected
        switch event.keyCode {
        case 36, 76: onFocus?(selected)
        case 49: toggle(selected)
        case 125, 126:
            let step = event.keyCode == 125 ? 1 : -1, count = RytmSection.allCases.count
            RytmSection(rawValue: (selected.rawValue + step + count) % count).map(select)
        default: super.keyDown(with: event)
        }
    }

    // MARK: Text

    /// Header line: what the section shows right now.
    private func summary(_ section: RytmSection, machine: RytmMachine?) -> String {
        let name = rytmPadName(track)
        switch section {
        case .soundKit: return "\(link.kitName.isEmpty ? "KIT NOT READ" : link.kitName) · \(name) \(machine?.name ?? "--")"
        case .synth: return "\(name) · \(machine?.name ?? "MACHINE NOT READ")"
        case .sample: return link.sampleSlot(track: track).map { $0 == 0 ? "SMP OFF" : "SMP \($0)" } ?? "SMP --"
        case .filter: return "TYP " + rytmFilterParams[6].display(link.value(rytmFilterParams[6], track: track).value)
        case .filterEnvelope:
            let restart = link.soundByte(track: track, offset: 0x7D).map { $0 & 2 != 0 ? "FILTER" : "OFF" } ?? "--"
            return "RESTART (ENV RESET) \(restart) · READ ONLY"
        case .amp: return "ACCENT \(link.soundByte(track: track, offset: 0x5C).map { "\($0)" } ?? "--") · READ ONLY"
        case .modulation: return "LFO → " + rytmLFOParams[3].display(link.value(rytmLFOParams[3], track: track).value)
        case .fx: return "\(name) SENDS + FX TRACK " + (link.channel(track: rytmFXTrack).map { "CH \($0 + 1)" } ?? "NO CH")
        case .performance: return "12 MACROS · 12 SCENES · KIT \(link.kitName.isEmpty ? "--" : link.kitName)"
        case .sequencer:
            guard let pattern = link.pattern else { return "TRIG DEFAULTS · PATTERN NOT READ" }
            let locks = rytmPatternLocks(pattern: pattern, track: track)
            return "TRIG DEFAULTS · \(locks.lanes) LOCK LANE(S) ON \(locks.steps) STEP(S)"
        }
    }
    /// Body text of the sections that have no knobs: what can be done here and what only the machine does.
    private func facts(_ section: RytmSection) -> String {
        switch section {
        case .soundKit:
            return "Kit \(link.kitName.isEmpty ? "not read yet" : link.kitName); track \(rytmPadName(track)), " +
                (link.channel(track: track).map { "MIDI CH \($0 + 1)" } ?? "no MIDI channel") + ". OPEN = project sample slots and +Drive. " +
                "Kit and sound load / save and the sound browser are on the machine: the Rytm has no MIDI command for them."
        case .performance:
            return "OPEN = PADS › PERF: each pad lists what its macro modulates, pressure read live; SCNE does the same for scenes. " +
                "Macros and scene locks are set on the machine; scene recall is not sent (CC 92 value format undocumented)."
        case .synth where link.machine(track: track) == nil:
            return "Machine not read yet: the SRC knobs appear once the Rytm's kit has been read."
        default: return ""
        }
    }
}
