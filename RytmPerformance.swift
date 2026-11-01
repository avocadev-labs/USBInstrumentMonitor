import Cocoa
import CoreVideo
import os

// ECO / BALANCED / FULL: how often, and whether, the Rytm panel redraws. A performance mode only shapes UI
// rendering (meters, pad flashes, screen mirror, decorative motion, the panel's status refresh). MIDI, the
// clock, transport, Overbridge and the host's automation never read it and behave identically in every mode.
// The choice is a Mac-side preference (UserDefaults `rytmPerformanceMode`) that the plug-in also saves in its
// state, never sent to the machine.

enum RytmPerformanceMode: Int, CaseIterable {
    case eco, balanced, full
    static let defaultsKey = "rytmPerformanceMode"
    static let didChange = Notification.Name("local.monitor.rytm.performanceModeDidChange")
    static let fallback = RytmPerformanceMode.balanced

    /// The chosen mode; BALANCED when nothing was chosen yet or the stored value is unknown.
    static var current: RytmPerformanceMode {
        get { (monitorDefaults.object(forKey: defaultsKey) as? Int).flatMap(RytmPerformanceMode.init) ?? fallback }
        set {
            guard newValue != current else { return }
            monitorDefaults.set(newValue.rawValue, forKey: defaultsKey)
            RytmUIClock.shared.budgetChanged()
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
    /// The stored value was replaced behind the setter's back (plug-in state restore): re-pace and notify.
    static func storedValueChanged() {
        RytmUIClock.shared.budgetChanged()
        NotificationCenter.default.post(name: didChange, object: nil)
    }
    var title: String { ["ECO", "BALANCED", "FULL"][rawValue] }
    var summary: String {
        ["Minimum CPU and RAM: no animations, redraw only on change, slow meters.",
         "Responsive panel with light animations and smooth pad feedback.",
         "Every animation and meter at full refresh rate."][rawValue]
    }
    var budget: RytmRenderBudget { [RytmRenderBudget.eco, .balanced, .full][rawValue] }
}

/// Kinds of periodic UI work. Every ticker names one, and the budget gives each a rate.
enum RytmUIChannel: Int, CaseIterable {
    case meter          // level meters, LED ladders
    case visualization  // screen mirror, waveform / parameter displays
    case padFeedback    // pad flashes, velocity glow, step cursor
    case animation      // purely decorative motion (fades, pulses, boot sequence)
    case statusPoll     // UI-side status refresh: transport readout, power phase, key lights and their blinking
}

/// What a performance tier allows: a refresh rate per channel (0 = suspended) and three policy flags.
struct RytmRenderBudget: Equatable {
    let hz: [Double]
    /// False: views skip motion and jump to the end state.
    let animations: Bool
    /// True: a ticker runs only after `notifyChanged()`; false: every interval regardless.
    let repaintOnlyOnChange: Bool
    /// True: tickers whose view is hidden (an unselected tab) or off screen are skipped.
    let suspendHiddenViews: Bool

    func hz(_ channel: RytmUIChannel) -> Double { hz[channel.rawValue] }
    /// The one master clock rate that serves every channel (their maximum).
    var clockHz: Double { hz.max() ?? 0 }
    var isSuspended: Bool { clockHz <= 0 }

    // Rates per channel in RytmUIChannel order: meter, visualization, padFeedback, animation, statusPoll.
    // ECO keeps meters legible (10 Hz), drops decoration entirely and halves the status poll (10 Hz still shows the
    // 4 Hz REC blink); BALANCED is a 30 Hz UI with 60 Hz pads so hits never feel late and today's 20 Hz status
    // poll; FULL runs the drawing at display rate.
    static let eco = RytmRenderBudget(hz: [10, 8, 15, 0, 10], animations: false, repaintOnlyOnChange: true, suspendHiddenViews: true)
    static let balanced = RytmRenderBudget(hz: [30, 24, 60, 30, 20], animations: true, repaintOnlyOnChange: true, suspendHiddenViews: true)
    static let full = RytmRenderBudget(hz: [60, 60, 60, 60, 20], animations: true, repaintOnlyOnChange: false, suspendHiddenViews: false)
    /// No panel on screen: nothing may run, whatever the mode.
    static let suspended = RytmRenderBudget(hz: [0, 0, 0, 0, 0], animations: false, repaintOnlyOnChange: true, suspendHiddenViews: true)
}

/// Frame pacer for one ticker against a caller-supplied clock, so it is deterministic and testable without timers.
struct RytmRefreshGate {
    /// A tick arriving a little early still counts: a 60 Hz gate fed by a 60 Hz display would otherwise drop
    /// every frame whose timestamp jitters a few microseconds short.
    static let earlyTolerance = 0.25
    private(set) var hz = 0.0
    private var interval = 0.0
    private var nextFire = 0.0
    private var armed = false

    mutating func setRate(_ rate: Double) {
        hz = max(rate, 0)
        interval = hz > 0 ? 1 / hz : 0
        reset()
    }
    mutating func reset() { armed = false; nextFire = 0 }
    /// True when the next scheduled fire has (almost) arrived. A tick more than one interval late re-anchors the
    /// schedule instead of bursting.
    mutating func shouldFire(now: Double) -> Bool {
        guard hz > 0 else { return false }
        guard armed else { armed = true; nextFire = now + interval; return true }
        guard now >= nextFire - interval * Self.earlyTolerance else { return false }
        nextFire += interval
        if nextFire <= now { nextFire = now + interval }
        return true
    }
}

/// One registered periodic UI job. Keep it alive for as long as the job should run; it unregisters itself when it
/// goes away. Call `notifyChanged()` from any thread when the value the view shows moved: in ECO and BALANCED a
/// ticker only runs after that, in FULL every interval regardless. A job that pulls its data (meter peaks, a
/// time-based animation frame) is registered with `polls: true` and runs every interval in every mode.
final class RytmUITicker {
    let channel: RytmUIChannel
    /// The view whose visibility gates this job; nil for jobs with no view of their own.
    weak var view: NSView?
    let tracksVisibility: Bool
    let polls: Bool
    fileprivate let onTick: () -> Void
    fileprivate var gate = RytmRefreshGate()
    private let dirty = OSAllocatedUnfairLock(initialState: true)

    fileprivate init(channel: RytmUIChannel, view: NSView?, polls: Bool, onTick: @escaping () -> Void) {
        self.channel = channel; self.view = view; tracksVisibility = view != nil; self.polls = polls; self.onTick = onTick
    }
    deinit { RytmUIClock.shared.remove(self) }

    func notifyChanged() { dirty.withLock { $0 = true } }
    fileprivate func consumeDirty() -> Bool { polls || dirty.withLock { let was = $0; $0 = false; return was } }
}

/// True when the view can be seen: in a visible, un-miniaturised window and not hidden. A plug-in editor that was
/// closed has no window at all, which is what suspends the clock. (Occlusion and Space membership are reported
/// late or not at all in some hosts, so they are not consulted.)
func rytmViewIsOnScreen(_ view: NSView) -> Bool {
    guard let window = view.window, window.isVisible, !window.isMiniaturized else { return false }
    return !view.isHiddenOrHasHiddenAncestor
}

/// The single UI clock behind every periodic redraw of the Rytm panel. Panels register their root view; tickers run
/// only while at least one registered panel is on screen (the plug-in editor being closed removes the panel's view from
/// its window, which suspends everything regardless of mode). Tiers of 30 Hz and more ride the display link (on
/// macOS 14+ the panel view's own CADisplayLink, which fires on the main thread and pauses by itself when the view is
/// off screen); ECO and the hidden-panel probe use a plain low-rate Timer so an idle panel wakes the main thread as
/// rarely as possible.
final class RytmUIClock: NSObject {
    static let shared = RytmUIClock()
    /// Rate at which a hidden panel is re-checked for coming back on screen.
    static let hiddenProbeHz = 1.0
    /// Budgets at or above this rate are driven by the display link instead of a Timer.
    static let displayLinkThresholdHz = 30.0

    struct Counters: Equatable {
        var clockTicks = 0, callbacks = 0, skippedPaced = 0, skippedHidden = 0, skippedClean = 0
    }

    /// The budget in force right now: the mode's tier folded with panel visibility. Main thread.
    private(set) var budget = RytmRenderBudget.suspended
    var animationsEnabled: Bool { budget.animations }
    private(set) var counters = Counters()
    /// Nominal rate of the active clock source (0 = stopped).
    private(set) var clockHz = 0.0
    /// Set by tests to drive the clock by hand instead of a timer or display link.
    var manualClock = false

    private var panels = NSHashTable<NSView>.weakObjects()
    private var tickers: [RytmUITicker] = []    // unowned by the clock: entries are kept alive by their owners
    private let tickerLock = NSLock()
    private var panelsOnScreen = false
    private var displayLink: CVDisplayLink?
    /// A CADisplayLink on macOS 14+, kept untyped so the class still compiles for the macOS 13 target.
    private var viewDisplayLink: AnyObject?
    private var timer: Timer?
    private var inCallback = false
    private var clockChangePending = false
    private var observers: [NSObjectProtocol] = []

    private override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSPopover.didShowNotification, NSPopover.didCloseNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshActivity() })
        }
    }

    // MARK: - Panels and tickers

    /// Registers a panel's root view. The clock runs while any registered panel is on screen. Window notifications
    /// cover most changes; a view that is moved between windows directly (the plug-in editor) also calls
    /// `refreshActivity()` from its `viewDidMoveToWindow()`.
    func attachPanel(_ view: NSView) { panels.add(view); refreshActivity() }
    func detachPanel(_ view: NSView) { panels.remove(view); refreshActivity() }

    /// Registers a periodic job. Pass the view it draws so hidden-tab suspension applies; nil for view-less jobs.
    /// `polls`: the job reads its source itself and has nobody to call `notifyChanged()`, so it runs every interval.
    func add(_ channel: RytmUIChannel, view: NSView?, polls: Bool = false, onTick: @escaping () -> Void) -> RytmUITicker {
        let ticker = RytmUITicker(channel: channel, view: view, polls: polls, onTick: onTick)
        ticker.gate.setRate(budget.hz(channel))
        tickerLock.withLock { tickers.append(ticker) }
        return ticker
    }
    /// The common case: mark `view` for redraw at the channel's rate once it reported a change.
    func addRedraw(_ channel: RytmUIChannel, view: NSView) -> RytmUITicker {
        add(channel, view: view) { [weak view] in view?.needsDisplay = true }
    }
    fileprivate func remove(_ ticker: RytmUITicker) {
        tickerLock.withLock { tickers.removeAll { $0 === ticker } }
    }
    func resetCounters() { counters = Counters() }

    // MARK: - Budget and clock source

    /// The mode changed: re-pace every ticker and pick the clock source for the new tier.
    func budgetChanged() { applyBudget() }

    func refreshActivity() {
        let visible = panels.allObjects.contains(where: rytmViewIsOnScreen)
        let attached = panels.count > 0
        if visible == panelsOnScreen, attached == panelsAttached { return }
        panelsOnScreen = visible; panelsAttached = attached
        applyBudget()
    }
    private var panelsAttached = false

    private func applyBudget() {
        budget = panelsOnScreen ? RytmPerformanceMode.current.budget : .suspended
        let snapshot = tickerLock.withLock { tickers }
        for ticker in snapshot {
            ticker.gate.setRate(budget.hz(ticker.channel))
            ticker.notifyChanged() // a tier change redraws everything once
        }
        reconfigureClock()
    }

    private func reconfigureClock() {
        // The display link and timer must not be torn down from inside their own callback.
        if inCallback {
            if !clockChangePending {
                clockChangePending = true
                DispatchQueue.main.async { [weak self] in self?.clockChangePending = false; self?.reconfigureClock() }
            }
            return
        }
        let hz = budget.isSuspended ? (panelsAttached ? Self.hiddenProbeHz : 0) : budget.clockHz
        let useDisplayLink = hz >= Self.displayLinkThresholdHz
        clockHz = hz
        if !useDisplayLink { stopDisplayLink() }
        if useDisplayLink || hz <= 0 { timer?.invalidate(); timer = nil }
        guard !manualClock, hz > 0 else { return }
        if useDisplayLink { startDisplayLink() } else if timer == nil { startTimer(hz: hz) }
    }

    private func startTimer(hz: Double) {
        let t = Timer(timeInterval: 1 / hz, repeats: true) { [weak self] _ in self?.onClock() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func startDisplayLink() {
        if #available(macOS 14, *) {
            guard viewDisplayLink == nil else { return }
            guard let view = panels.allObjects.first(where: rytmViewIsOnScreen) else { startTimer(hz: 60); return }
            let link = view.displayLink(target: self, selector: #selector(displayLinkFired))
            link.add(to: .main, forMode: .common)
            viewDisplayLink = link
            // A view that just entered a window gets its first display-link frame up to a second later; a timer
            // covers that gap and hands over on the first frame.
            if timer == nil { startTimer(hz: budget.clockHz) }
            return
        }
        guard displayLink == nil else { return }
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithActiveCGDisplays(&link) == kCVReturnSuccess, let link else { startTimer(hz: 60); return }
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        CVDisplayLinkSetOutputCallback(link, { _, _, _, _, _, context in
            guard let context else { return kCVReturnSuccess }
            let clock = Unmanaged<RytmUIClock>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { clock.onClock() }
            return kCVReturnSuccess
        }, pointer)
        CVDisplayLinkStart(link)
        displayLink = link
    }
    private func stopDisplayLink() {
        if #available(macOS 14, *) { (viewDisplayLink as? CADisplayLink)?.invalidate() }
        viewDisplayLink = nil
        guard let link = displayLink else { return }
        CVDisplayLinkStop(link)
        displayLink = nil
    }
    @objc private func displayLinkFired(_ link: AnyObject) {
        timer?.invalidate(); timer = nil
        onClock()
    }

    // MARK: - Ticking

    /// One clock tick: runs every ticker whose interval elapsed, whose view is visible and which has something new.
    func onClock() {
        counters.clockTicks += 1
        inCallback = true
        defer { inCallback = false }
        refreshActivity()
        guard !budget.isSuspended else { return }
        let now = CACurrentMediaTime()
        for ticker in tickerLock.withLock({ tickers }) { run(ticker, now: now) }
    }

    private func run(_ ticker: RytmUITicker, now: Double) {
        guard ticker.gate.shouldFire(now: now) else { counters.skippedPaced += 1; return }
        if ticker.tracksVisibility {
            guard let view = ticker.view, !budget.suspendHiddenViews || rytmViewIsOnScreen(view) else { counters.skippedHidden += 1; return }
        }
        let changed = ticker.consumeDirty()
        guard changed || !budget.repaintOnlyOnChange else { counters.skippedClean += 1; return }
        counters.callbacks += 1
        ticker.onTick()
    }
}

// MARK: - Leaf glyph

/// The small leaf that marks ECO: filled outline with a darker midrib, fitted into `rect` (any orientation).
func rytmDrawLeaf(in rect: NSRect, color: NSColor) {
    let side = min(rect.width, rect.height)
    let box = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side).insetBy(dx: side * 0.05, dy: side * 0.05)
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: box.minX + x * box.width, y: box.minY + y * box.height) }
    let outline = NSBezierPath()
    outline.move(to: p(0.08, 0.08))
    outline.curve(to: p(0.92, 0.92), controlPoint1: p(0.05, 0.55), controlPoint2: p(0.40, 0.92))
    outline.curve(to: p(0.08, 0.08), controlPoint1: p(0.92, 0.40), controlPoint2: p(0.55, 0.05))
    outline.close()
    color.setFill(); outline.fill()
    let rib = NSBezierPath()
    rib.move(to: p(0.92, 0.92))
    rib.curve(to: p(0.14, 0.14), controlPoint1: p(0.70, 0.70), controlPoint2: p(0.40, 0.45))
    rib.lineWidth = max(1, side * 0.07)
    color.blended(withFraction: 0.6, of: .black)?.setStroke(); rib.stroke()
}

// MARK: - Measuring

/// Process CPU and memory as the kernel reports them, so mode comparisons measure what Activity Monitor shows.
struct RytmResourceSample {
    var wallSeconds = 0.0
    var processCpuSeconds = 0.0   // user + system, every thread
    var threadCpuSeconds = 0.0    // the calling thread (the main thread, for UI work)
    var footprintBytes = 0        // physical footprint

    static func now() -> RytmResourceSample {
        var s = RytmResourceSample(wallSeconds: CACurrentMediaTime())
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            s.processCpuSeconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) * 1e-6
        }
        var thread = thread_basic_info()
        var threadCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let selfThread = mach_thread_self()
        let threadResult = withUnsafeMutablePointer(to: &thread) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(threadCount)) { thread_info(selfThread, thread_flavor_t(THREAD_BASIC_INFO), $0, &threadCount) }
        }
        mach_port_deallocate(mach_task_self_, selfThread)
        if threadResult == KERN_SUCCESS {
            s.threadCpuSeconds = Double(thread.user_time.seconds + thread.system_time.seconds) + Double(thread.user_time.microseconds + thread.system_time.microseconds) * 1e-6
        }
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount) }
        }
        if vmResult == KERN_SUCCESS { s.footprintBytes = Int(vm.phys_footprint) }
        return s
    }
}

struct RytmResourceDelta {
    let seconds: Double
    let processCpuPercent: Double   // 100 = one core fully busy
    let threadCpuPercent: Double
    let footprintBytes: Int
    let footprintChange: Int

    init(from a: RytmResourceSample, to b: RytmResourceSample) {
        seconds = b.wallSeconds - a.wallSeconds
        let scale = seconds > 0 ? 100 / seconds : 0
        processCpuPercent = (b.processCpuSeconds - a.processCpuSeconds) * scale
        threadCpuPercent = (b.threadCpuSeconds - a.threadCpuSeconds) * scale
        footprintBytes = b.footprintBytes
        footprintChange = b.footprintBytes - a.footprintBytes
    }
}

struct RytmBenchResult {
    let label: String
    let resources: RytmResourceDelta
    let counters: RytmUIClock.Counters
}

/// Cycles the live panel through performance modes and records real process CPU, main-thread CPU, physical footprint
/// and the clock's counters for each. Runs on the main thread with the panel on screen, so the numbers include painting.
final class RytmPerformanceBench {
    private let order: [RytmPerformanceMode]
    private let seconds: Double
    private let settle: Double
    private let done: ([RytmBenchResult]) -> Void
    private var index = 0
    private var original = RytmPerformanceMode.current
    private var before = RytmResourceSample.now()
    private var results: [RytmBenchResult] = []
    /// A running bench owns itself until `done`, so callers need not keep a reference.
    private var running: RytmPerformanceBench?

    init(order: [RytmPerformanceMode] = RytmPerformanceMode.allCases, secondsPerMode: Double, settleSeconds: Double = 1, done: @escaping ([RytmBenchResult]) -> Void) {
        self.order = order; seconds = secondsPerMode; settle = settleSeconds; self.done = done
    }

    func start() {
        original = RytmPerformanceMode.current
        results = []; index = 0; running = self
        guard !order.isEmpty else { finish(); return }
        beginMode()
    }
    private func finish() {
        running = nil
        done(results)
    }

    private func beginMode() {
        RytmPerformanceMode.current = order[index]
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [self] in
            RytmUIClock.shared.resetCounters()
            before = .now()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in finishMode() }
        }
    }

    private func finishMode() {
        results.append(RytmBenchResult(label: order[index].title, resources: RytmResourceDelta(from: before, to: .now()), counters: RytmUIClock.shared.counters))
        index += 1
        if index < order.count { beginMode(); return }
        RytmPerformanceMode.current = original
        finish()
    }

    /// Measures whatever is running right now for `seconds` under `label`, without changing the mode.
    static func measure(_ label: String, seconds: Double, done: @escaping (RytmBenchResult) -> Void) {
        RytmUIClock.shared.resetCounters()
        let before = RytmResourceSample.now()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            done(RytmBenchResult(label: label, resources: RytmResourceDelta(from: before, to: .now()), counters: RytmUIClock.shared.counters))
        }
    }

    static func table(_ results: [RytmBenchResult], title: String) -> String {
        func col(_ text: String, _ width: Int) -> String { text.padding(toLength: max(width, text.count + 1), withPad: " ", startingAt: 0) }
        func mb(_ bytes: Int) -> String { String(format: "%.1f", Double(bytes) / 1_048_576) }
        var out = title + "\n" + col("mode", 10) + col("secs", 6) + col("proc CPU%", 11) + col("UI CPU%", 9) + col("footprint MB", 14)
            + col("delta MB", 10) + col("clock", 7) + col("callbacks", 11) + col("paced", 7) + col("hidden", 8) + "clean\n"
        for r in results {
            out += col(r.label, 10) + col(String(format: "%.1f", r.resources.seconds), 6) + col(String(format: "%.2f", r.resources.processCpuPercent), 11)
                + col(String(format: "%.2f", r.resources.threadCpuPercent), 9) + col(mb(r.resources.footprintBytes), 14) + col(mb(r.resources.footprintChange), 10)
                + col(String(r.counters.clockTicks), 7) + col(String(r.counters.callbacks), 11) + col(String(r.counters.skippedPaced), 7)
                + col(String(r.counters.skippedHidden), 8) + String(r.counters.skippedClean) + "\n"
        }
        return out
    }

    static func csv(_ results: [RytmBenchResult]) -> String {
        var out = "mode,seconds,process_cpu_percent,ui_thread_cpu_percent,footprint_bytes,footprint_change_bytes,clock_ticks,callbacks,skipped_paced,skipped_hidden,skipped_clean\n"
        for r in results {
            out += [r.label.lowercased(), String(format: "%.3f", r.resources.seconds), String(format: "%.3f", r.resources.processCpuPercent),
                    String(format: "%.3f", r.resources.threadCpuPercent), String(r.resources.footprintBytes), String(r.resources.footprintChange),
                    String(r.counters.clockTicks), String(r.counters.callbacks), String(r.counters.skippedPaced), String(r.counters.skippedHidden),
                    String(r.counters.skippedClean)].joined(separator: ",") + "\n"
        }
        return out
    }
}
