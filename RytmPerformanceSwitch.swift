import Cocoa

// SETTINGS → PERFORMANCE on the Rytm panel: the ECO | BALANCED | FULL keys in the panel's hardware style (the chosen
// one lit white, ECO carrying a small leaf), the leaf that sits by the panel title while ECO is on, and the footer row
// that holds them. Only drawing rates change with the choice; see RytmPerformance.swift.

/// Three small keys like GREY | BLACK: a key sinks while held and the mode changes on release inside the same key.
final class RytmPerformanceSwitch: NSView {
    static let size = NSSize(width: 212, height: 18)
    var mode = RytmPerformanceMode.current { didSet { if mode != oldValue { needsDisplay = true; setAccessibilityValue(mode.title) } } }
    var onChoose: ((RytmPerformanceMode) -> Void)?
    private var pressed: RytmPerformanceMode?
    private var held: RytmPerformanceMode?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Rytm performance mode"); setAccessibilityValue(mode.title)
        toolTip = RytmPerformanceMode.allCases.map { "\($0.title): \($0.summary)" }.joined(separator: "\n")
            + "\nOnly the panel's drawing changes; MIDI, clock, transport and Overbridge are identical in every mode."
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func keyRect(_ key: RytmPerformanceMode) -> NSRect {
        let gap: CGFloat = 4, count = CGFloat(RytmPerformanceMode.allCases.count)
        let width = ((bounds.width - gap * (count - 1)) / count).rounded(.down)
        return NSRect(x: CGFloat(key.rawValue) * (width + gap), y: 0, width: width, height: bounds.height)
    }
    private func key(at event: NSEvent) -> RytmPerformanceMode? {
        let point = convert(event.locationInWindow, from: nil)
        return RytmPerformanceMode.allCases.first { keyRect($0).contains(point) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { held = key(at: event); pressed = held; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) {
        let over = key(at: event) == held ? held : nil
        if over != pressed { pressed = over; needsDisplay = true }
    }
    override func mouseUp(with event: NSEvent) {
        let chosen = pressed
        pressed = nil; held = nil; needsDisplay = true
        if let chosen, chosen != mode { onChoose?(chosen) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for key in RytmPerformanceMode.allCases {
            let level: LEDLevel = key == mode ? .full : .dark
            let face = drawLEDKeyBody(in: keyRect(key), radius: 3, color: rytmWhite, level: level, pressed: key == pressed, flipped: true)
            drawLEDLegend(color: rytmWhite, level: level, dim: false) { colour in
                let text = NSAttributedString(string: octaPixelText(key.title), attributes: [.font: octaFont(10), .foregroundColor: colour])
                let size = text.size()
                var origin = NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2)
                if key == .eco {
                    // The leaf and the word share the key, centred together.
                    let leaf = face.height - 6
                    origin.x += leaf / 2 + 1
                    rytmDrawLeaf(in: NSRect(x: origin.x - leaf - 3, y: face.midY - leaf / 2, width: leaf, height: leaf), color: colour)
                }
                text.draw(at: origin)
            }
        }
    }
}

/// The leaf shown by the panel title while ECO is on, so the mode reads at a glance from any view.
final class RytmEcoLeafView: NSView {
    override func draw(_ dirtyRect: NSRect) { rytmDrawLeaf(in: bounds, color: ledPlayGreen) }
    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "ECO performance mode: the panel redraws as little as possible. Sound, MIDI and sync are unchanged."
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("ECO performance mode")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

extension LaneControls {
    /// Height the SETTINGS row adds under the machine controls of the Rytm panel.
    static let rytmSettingsRowHeight: CGFloat = 50

    /// Adds the SETTINGS caption, the PERFORMANCE label, the ECO | BALANCED | FULL keys and the title leaf.
    func installRytmPerformanceSwitch(in view: NSView) {
        rytmPerformanceSwitch.onChoose = { [weak self] mode in self?.chooseRytmPerformance(mode) }
        rytmPerformanceLabel.font = octaFont(10); rytmPerformanceLabel.textColor = .tertiaryLabelColor
        rytmPerformanceLabel.stringValue = "PERFORMANCE"
        for sub in [rytmSettingsLabel, rytmPerformanceLabel, rytmPerformanceSwitch, rytmEcoLeaf] { view.addSubview(sub) }
        rytmPerformanceObserver = NotificationCenter.default.addObserver(forName: RytmPerformanceMode.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.showRytmPerformance()
        }
        showRytmPerformance()
        rytmStartPerformanceBenchIfRequested(panel: self)
    }
    func chooseRytmPerformance(_ mode: RytmPerformanceMode) {
        guard mode != RytmPerformanceMode.current else { return }
        RytmPerformanceMode.current = mode
        showRytmPerformance()
    }
    /// Lights the chosen key and shows or hides the title leaf. Nothing is rebuilt; views keep their state.
    func showRytmPerformance() {
        let mode = RytmPerformanceMode.current
        rytmPerformanceSwitch.mode = mode
        rytmEcoLeaf.isHidden = mode != .eco
    }
    /// The SETTINGS row under MONITOR · APP; returns its divider.
    func layoutRytmSettingsRow(top: CGFloat, panelHeight height: CGFloat, titleWidth: CGFloat) -> NSRect {
        let m = OctaMetrics.self, right = m.width - m.margin
        func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ boxHeight: CGFloat) -> NSRect { panelRect(x, top, width, boxHeight, panelHeight: height) }
        rytmSettingsLabel.font = octaFont(10); rytmSettingsLabel.textColor = .tertiaryLabelColor
        rytmSettingsLabel.stringValue = "SETTINGS"
        rytmSettingsLabel.frame = box(m.margin, top + 8, 120, 14)
        rytmPerformanceLabel.frame = box(m.margin, top + 26, 96, 14)
        rytmPerformanceSwitch.frame = box(m.margin + 100, top + 24, RytmPerformanceSwitch.size.width, RytmPerformanceSwitch.size.height)
        rytmEcoLeaf.frame = box(m.margin + titleWidth + 12, 20, 20, 20)
        return box(m.margin, top + 2, right - m.margin, 1)
    }
}

/// Mode storage, tiers, pacing, the keys and the clock's suspension rules; returns one PASS line.
func rytmPerformanceSelfTest() -> String {
    let saved = monitorDefaults.object(forKey: RytmPerformanceMode.defaultsKey)
    defer { monitorDefaults.set(saved, forKey: RytmPerformanceMode.defaultsKey); RytmPerformanceMode.storedValueChanged() }
    monitorDefaults.removeObject(forKey: RytmPerformanceMode.defaultsKey)
    precondition(RytmPerformanceMode.current == .balanced, "BALANCED when nothing was chosen")
    RytmPerformanceMode.current = .eco
    precondition(RytmPerformanceMode.current == .eco && monitorDefaults.integer(forKey: RytmPerformanceMode.defaultsKey) == 0, "the choice is stored")
    monitorDefaults.set(99, forKey: RytmPerformanceMode.defaultsKey)
    precondition(RytmPerformanceMode.current == .balanced, "an unknown stored value falls back")
    for channel in RytmUIChannel.allCases {
        precondition(RytmRenderBudget.eco.hz(channel) <= RytmRenderBudget.balanced.hz(channel)
                     && RytmRenderBudget.balanced.hz(channel) <= RytmRenderBudget.full.hz(channel), "tiers never slow down from ECO to FULL")
    }
    precondition(RytmRenderBudget.eco.hz(.animation) == 0 && !RytmRenderBudget.eco.animations && RytmRenderBudget.eco.hz(.statusPoll) >= 8,
                 "ECO: no animation, REC blink still visible")
    precondition(RytmRenderBudget.full.clockHz == 60 && !RytmRenderBudget.full.repaintOnlyOnChange && RytmRenderBudget.suspended.isSuspended, "FULL / suspended")
    var gate = RytmRefreshGate(); gate.setRate(10)
    precondition(gate.shouldFire(now: 1) && !gate.shouldFire(now: 1.05) && gate.shouldFire(now: 1.1) && gate.shouldFire(now: 5) && !gate.shouldFire(now: 5.05), "pacing, no bursts")

    let control = RytmPerformanceSwitch(frame: NSRect(origin: .zero, size: RytmPerformanceSwitch.size))
    let rects = RytmPerformanceMode.allCases.map(control.keyRect)
    precondition(!rects[0].intersects(rects[1]) && !rects[1].intersects(rects[2]) && control.bounds.contains(rects[2]), "three separate keys")

    // Clock: an off-screen panel renders nothing; a hidden view and an unchanged value are skipped in ECO.
    let clock = RytmUIClock.shared
    clock.manualClock = true
    defer { clock.manualClock = false; clock.budgetChanged() }
    let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 100, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 60)), hidden = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 60))
    hidden.isHidden = true; root.addSubview(hidden); window.contentView = root
    var shown = 0, hiddenRuns = 0, polled = 0
    let a = clock.add(.meter, view: root) { shown += 1 }, b = clock.add(.meter, view: hidden) { hiddenRuns += 1 }, c = clock.add(.statusPoll, view: nil, polls: true) { polled += 1 }
    clock.attachPanel(root)
    defer { clock.detachPanel(root); window.orderOut(nil); _ = (a, b, c) }
    clock.onClock()
    precondition(shown == 0 && clock.budget.isSuspended, "a panel whose window is not on screen renders nothing")
    window.orderFrontRegardless()
    RytmPerformanceMode.current = .eco
    clock.refreshActivity()
    precondition(!clock.budget.isSuspended && clock.budget == .eco, "on screen: the ECO tier applies")
    for _ in 0..<4 { clock.onClock() }
    precondition(shown == 1 && hiddenRuns == 0 && polled >= 1, "ECO: changed view drawn once (\(shown)), hidden view skipped, polling job runs")
    RytmPerformanceMode.current = .full
    for _ in 0..<3 { clock.onClock() }
    precondition(hiddenRuns >= 1 && shown >= 2, "FULL: every interval, hidden views included")
    root.removeFromSuperview(); window.contentView = NSView(); clock.refreshActivity()
    precondition(clock.budget.isSuspended && clock.animationsEnabled == false, "panel left its window (editor closed): suspended")
    return "PASS: Rytm performance: ECO | BALANCED | FULL stored locally and in plug-in state, tiers meter/viz/pads/anim/status, display-link or timer clock, suspended off screen, leaf on ECO"
}

// MARK: - Measuring

/// `RYTM_PERF_BENCH=<seconds>` in the environment: once the panel is on screen, run ECO → BALANCED → FULL for that long
/// each, then miniaturise the window for the same time to measure the suspended clock, and print the table and write it
/// with a CSV to ~/Documents/Research/reports. `RYTM_PERF_BENCH_VIEW=PADS|SOUND|REC|MIXR` opens that view first.
/// A measuring aid for Rytm.app and the plug-in's Standalone; inert without the variable.
func rytmStartPerformanceBenchIfRequested(panel: LaneControls) {
    let environment = ProcessInfo.processInfo.environment
    guard let text = environment["RYTM_PERF_BENCH"], let seconds = Double(text), seconds > 0, let view = panel.container else { return }
    guard rytmViewIsOnScreen(view) else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { rytmStartPerformanceBenchIfRequested(panel: panel) }
        return
    }
    if let wanted = RytmView.allCases.first(where: { $0.title == environment["RYTM_PERF_BENCH_VIEW"] }) { panel.showRytmView(wanted) }
    RytmPerformanceBench(secondsPerMode: seconds) { modes in
        view.window?.miniaturize(nil)
        RytmPerformanceBench.measure("HIDDEN", seconds: seconds) { hidden in
            view.window?.deminiaturize(nil)
            rytmWritePerformanceReport(modes + [hidden], secondsPerMode: seconds, view: panel.rytmView.title)
        }
    }.start()
}

/// Prints the bench table and saves it (plus a CSV) under ~/Documents/Research/reports.
func rytmWritePerformanceReport(_ results: [RytmBenchResult], secondsPerMode: Double, view: String) {
    let host = ProcessInfo.processInfo.processName
    let title = "Rytm panel performance modes in \(host), \(view) view, \(String(format: "%.0f", secondsPerMode)) s per mode, HIDDEN = window miniaturised"
    let table = RytmPerformanceBench.table(results, title: title)
    FileHandle.standardError.write(Data(table.utf8))
    let stamp = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmm"; return f.string(from: Date()) }()
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Research/reports")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let base = folder.appendingPathComponent("Rytm performance \(host) \(view) \(stamp)")
    try? table.write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
    try? RytmPerformanceBench.csv(results).write(to: base.appendingPathExtension("csv"), atomically: true, encoding: .utf8)
}
