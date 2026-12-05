import Cocoa

/// Layout of the SDCR (Sidecar) view inside the Rytm panel, measured from the view's top.
enum SidecarMetrics {
    static let width: CGFloat = OctaMetrics.width, margin: CGFloat = OctaMetrics.margin
    static let stripTop: CGFloat = 8, stripHeight: CGFloat = 26
    static let screensTop: CGFloat = 44, screenHeight: CGFloat = 214
    static let keysTop = screensTop + screenHeight + 10
    static let height = keysTop + 40 + 12
}

/// A dark screen like the Rytm's own: a title and rows of pixel text, with optional load bars.
final class SidecarScreen: NSView {
    enum Row: Equatable {
        case big(String, NSColor)
        case pair(String, String)
        /// Two name/value pairs side by side, for the 12 tracks.
        case twin(String, String, String, String)
        case bar(String, CGFloat, String)
    }
    var title = "" { didSet { needsDisplay = true } }
    var rows: [Row] = [] { didSet { if rows != oldValue { needsDisplay = true } } }

    static let glass = NSColor(srgbRed: 0.035, green: 0.04, blue: 0.05, alpha: 1)
    static let ink = NSColor(srgbRed: 0.82, green: 0.9, blue: 1, alpha: 1)
    static let dim = NSColor(srgbRed: 0.56, green: 0.64, blue: 0.75, alpha: 1)
    static let accent = NSColor(srgbRed: 0.61, green: 0.8, blue: 1, alpha: 1)

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Self.glass.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        var y: CGFloat = 10
        draw(title, at: NSPoint(x: 12, y: y), size: 10, color: Self.accent)
        y += 22
        for row in rows {
            switch row {
            case .big(let text, let color):
                draw(text, at: NSPoint(x: 12, y: y), size: 25, color: color); y += 36
            case .pair(let name, let value):
                draw(name, at: NSPoint(x: 12, y: y), size: 10, color: Self.dim)
                let width = (value as NSString).size(withAttributes: [.font: octaFont(10)]).width
                draw(value, at: NSPoint(x: bounds.width - 12 - width, y: y), size: 10, color: Self.ink); y += 19
            case .twin(let name1, let value1, let name2, let value2):
                let half = bounds.width / 2
                for (index, (name, value)) in [(name1, value1), (name2, value2)].enumerated() {
                    let left = 12 + CGFloat(index) * half
                    draw(name, at: NSPoint(x: left, y: y), size: 10, color: Self.dim)
                    draw(value, at: NSPoint(x: left + 28, y: y), size: 10, color: value == "RYTM" ? Self.dim : Self.ink)
                }
                y += 19
            case .bar(let name, let fraction, let value):
                draw(name, at: NSPoint(x: 12, y: y), size: 10, color: Self.dim)
                let trough = NSRect(x: 48, y: y + 3, width: bounds.width - 110, height: 9)
                NSColor(white: 0.16, alpha: 1).setFill(); trough.fill()
                Self.accent.setFill(); NSRect(x: trough.minX, y: trough.minY, width: trough.width * max(0, min(1, fraction)), height: trough.height).fill()
                draw(value, at: NSPoint(x: bounds.width - 50, y: y), size: 10, color: Self.ink); y += 19
            }
        }
    }

    private func draw(_ text: String, at point: NSPoint, size: CGFloat, color: NSColor) {
        (octaPixelText(text) as NSString).draw(at: point, withAttributes: [.font: octaFont(size), .foregroundColor: color])
    }
}

/// The SDCR view's background: takes WAV / AIFF files and folders dropped from Finder.
final class SidecarDropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        SidecarUploadProtocol.audioFiles(files(sender)).isEmpty ? [] : .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropped = files(sender)
        guard !dropped.isEmpty else { return false }
        onDrop?(dropped)
        return true
    }
}

/// The Rytm panel's SDCR view: the Sidecar's status at a glance (stream, CPU, temperature, voices, card), pairing,
/// and SEND (files or a drop from Finder → the Pi's card, optionally into the POOL). It talks to the Pi's web API
/// through `SidecarLink`; nothing here changes a sound or the Rytm.
final class SidecarPanel: NSObject {
    let view = SidecarDropView()
    private let link: SidecarLink
    private let strip = NSTextField(labelWithString: "")
    private let streamScreen = SidecarScreen(), voiceScreen = SidecarScreen(), cardScreen = SidecarScreen()
    private var pairKey: NSButton!
    private var sendKey: NSButton!
    private var sender: SidecarSender?
    /// Shown in the strip instead of the status while a send runs and for a while after it.
    private var sendNote: String?

    init(link: SidecarLink) {
        self.link = link
        super.init()
        buildViews()
        refresh(nil, .offline)
    }

    // MARK: Building

    private func key(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        let cell = OctaKeyCell(); cell.fontSize = 10; cell.lightColor = rytmWhite
        applyOctaCell(button, cell)
        button.setButtonType(.momentaryPushIn)
        view.addSubview(button)
        return button
    }
    private func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        panelRect(x, top, width, height, panelHeight: SidecarMetrics.height)
    }

    private func buildViews() {
        let m = SidecarMetrics.self
        strip.font = octaFont(10); strip.textColor = .secondaryLabelColor; strip.lineBreakMode = .byTruncatingTail
        view.addSubview(strip)
        strip.frame = box(m.margin, m.stripTop, m.width - 2 * m.margin, m.stripHeight)
        let screens = [streamScreen, voiceScreen, cardScreen]
        let gap: CGFloat = 10, width = (m.width - 2 * m.margin - 2 * gap) / 3
        for (index, (screen, title)) in zip(screens, ["STREAM", "TRACKS", "CARD"]).enumerated() {
            screen.title = title
            view.addSubview(screen)
            screen.frame = box(m.margin + CGFloat(index) * (width + gap), m.screensTop, width, m.screenHeight)
        }
        pairKey = key("PAIR", #selector(pairClicked))
        pairKey.toolTip = "Pair this Mac with the 8-digit code on the Rytm's screen (UP + YES › SIDECAR MENU › WEB UI)"
        let web = key("WEB PAGE", #selector(webClicked))
        web.toolTip = "Open your Sidecar Web page (127.0.0.1:47610), starting it if needed; the Pi's own page if it cannot"
        sendKey = key("SEND", #selector(sendClicked))
        sendKey.toolTip = "Send WAV / AIFF files to the Sidecar's card (or drop them on this view), optionally into the POOL"
        let storage = key("STORAGE", #selector(storageClicked))
        storage.toolTip = "Drives on the Sidecar: space, what uses them, USB eject done by the Pi, and removing the SD card"
        let files = key("FILES", #selector(filesClicked))
        files.toolTip = "Browse the Sidecar's card and drives: upload folders, rename, download, select and delete"
        let window = key("SIDECAR", #selector(windowClicked))
        window.toolTip = "The Sidecar window: everything its web page shows, starting with the full Status page"
        let keys: [NSButton] = [window, pairKey, sendKey, files, storage, web], keyGap: CGFloat = 6
        let keyWidth = (m.width - 2 * m.margin - CGFloat(keys.count - 1) * keyGap) / CGFloat(keys.count)
        for (index, key) in keys.enumerated() { key.frame = box(m.margin + CGFloat(index) * (keyWidth + keyGap), m.keysTop, keyWidth, 40) }
        view.onDrop = { [weak self] urls in self?.send(urls) }
    }

    // MARK: Showing

    /// The view became visible: redraw on every poll. The link itself keeps polling for the menu-bar dot.
    func activate() {
        NotificationCenter.default.addObserver(self, selector: #selector(linkUpdated), name: SidecarLink.didUpdate, object: link)
        link.start()
        refresh(link.status, link.health)
    }
    func deactivate() { NotificationCenter.default.removeObserver(self, name: SidecarLink.didUpdate, object: link) }
    @objc private func linkUpdated() { refresh(link.status, link.health) }

    /// Redraws from one status (internal so the offscreen render can show a sample).
    func refresh(_ status: SidecarStatus?, _ health: SidecarHealth) {
        strip.stringValue = octaPixelText(sendNote ?? Self.stripText(status, health: health, host: link.host, paired: link.isPaired))
        pairKey.title = link.isPaired ? "PAIRED" : "PAIR"
        guard let s = status else {
            streamScreen.rows = [.big("OFFLINE", SidecarScreen.dim), .pair("PI", "not answering"), .pair("TRY", "Ethernet cable to the Mac")]
            voiceScreen.rows = []; cardScreen.rows = []
            return
        }
        var stream: [SidecarScreen.Row] = [s.streaming == true ? .big("OB OK", .systemGreen) : .big("OB STOP", .systemOrange)]
        stream.append(.pair("TEMP", s.temp.map { "\($0) °C" } ?? "–"))
        stream.append(.pair("CPU", s.cpu?.mhz.map { "\($0) MHz" } ?? "–"))
        for (index, load) in s.coreLoads.enumerated() { stream.append(.bar("C\(index)", CGFloat(load) / 100, "\(load)%")) }
        streamScreen.rows = stream
        voiceScreen.rows = Self.trackRows(s.trackMachines)
        cardScreen.rows = [
            .pair("FREE", s.cardText ?? "–"),
            .pair("WIFI", s.wifi?.connected == true ? "connected" : (s.wifi?.on == true ? "on" : "off")),
            .pair("REC", s.rec?.state == 0 ? "idle" : (s.rec?.take ?? "recording")),
            .pair("FX1", s.fx?.first?.type ?? "–"),
            .pair("FX2", s.fx?.dropFirst().first?.type ?? "–"),
            .pair("PAIR", link.isPaired ? "paired" : "not paired")
        ]
    }

    /// The 12 tracks two per row (BD SD / RS CP / …); RYTM = the Rytm plays the track itself.
    static func trackRows(_ machines: [String]) -> [SidecarScreen.Row] {
        let named = Array(zip(sidecarTrackNames, machines))
        return stride(from: 0, to: named.count, by: 2).map { i in
            let second = i + 1 < named.count ? named[i + 1] : ("", "")
            return .twin(named[i].0, named[i].1, second.0, second.1)
        }
    }

    /// "● SIDECAR 0.4.4 · 169.254.61.60 · up 3:20:34 · paired", or why it is offline / warning.
    static func stripText(_ status: SidecarStatus?, health: SidecarHealth, host: String, paired: Bool) -> String {
        guard let s = status else { return "SIDECAR not found at \(host)" }
        var parts = ["SIDECAR \(s.version ?? "?")", s.ip ?? host]
        if let up = s.uptimeText { parts.append("up \(up)") }
        parts.append(paired ? "paired" : "not paired")
        if case .warning(let why) = health { parts.append(why) }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    @objc private func pairClicked() {
        let alert = NSAlert()
        alert.messageText = "Pair with the Sidecar"
        alert.informativeText = "Type the 8-digit code from the Rytm (UP + YES › SIDECAR MENU › WEB UI)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.placeholderString = "12345678"
        alert.accessoryView = field
        alert.addButton(withTitle: "Pair"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let code = field.stringValue.filter(\.isNumber)
        guard code.count == 8 else { return showMessage("The code has 8 digits.") }
        link.pair(code: code) { [weak self] error in
            if let error { self?.showMessage(error) } else { self?.refresh(self?.link.status, self?.link.health ?? .offline) }
        }
    }

    @objc private func sendClicked() {
        let panel = NSOpenPanel()
        panel.message = "WAV / AIFF files or folders to send to the Sidecar"
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        send(panel.urls)
    }

    /// Asks where on the card (and whether into the POOL), checks pairing and space, then sends one file at a time.
    private func send(_ urls: [URL]) {
        guard sender == nil else { return showMessage("A send is still running.") }
        let files = SidecarUploadProtocol.audioFiles(urls)
        guard !files.isEmpty else { return showMessage("Nothing to send: only WAV and AIFF files go to the Sidecar.") }
        guard link.status != nil else { return showMessage("The Sidecar is not answering. Connect the Pi's Ethernet cable to the Mac.") }
        guard link.isPaired else {
            showMessage("Sending needs this Mac to be paired first.")
            return pairClicked()
        }
        guard let target = askTarget(count: files.count) else { return }
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        if let freeMB = link.status?.card?.freeMB, bytes / 1_048_576 >= freeMB {
            return showMessage("Not enough room on the Sidecar's card: \(bytes / 1_048_576) MB to send, \(freeMB) MB free.")
        }
        let sender = SidecarSender(link: link, files: files, target: target)
        sender.onProgress = { [weak self] p in
            self?.showNote("SENDING \(p.index)/\(p.count) · \(p.name) · \(Int(p.fraction * 100))% → \(target.folder)")
        }
        sender.onFinish = { [weak self] sent, failures in
            guard let self else { return }
            self.sender = nil
            self.sendKey.isEnabled = true
            let pool = target.pool == .none ? "" : " + POOL \(target.pool.rawValue) bank \(target.bank)"
            self.showNote("SENT \(sent) of \(files.count) to \(target.folder)\(pool)")
            if !failures.isEmpty { self.showMessage("Not sent:\n" + failures.joined(separator: "\n")) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.sender == nil else { return }
                self.showNote(nil)
            }
        }
        self.sender = sender
        sendKey.isEnabled = false
        sender.start()
    }

    private func showNote(_ note: String?) {
        sendNote = note
        refresh(link.status, link.health)
    }

    /// The card folder, POOL list and bank for this send, starting from the last send's choice; nil when cancelled.
    private func askTarget(count: Int) -> SidecarSendTarget? {
        var target = SidecarSendTarget.load(monitorDefaults)
        let alert = NSAlert()
        alert.messageText = "Send \(count) file\(count == 1 ? "" : "s") to the Sidecar"
        alert.informativeText = "Card folder (made if missing). POOL adds each file to the project's sample (SMP) or wavetable (WT) list, first free row of the bank."
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        let folder = NSTextField(frame: NSRect(x: 0, y: 32, width: 260, height: 24))
        folder.stringValue = target.folder
        let pool = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 130, height: 26))
        pool.addItems(withTitles: SidecarSendTarget.Pool.allCases.map(\.rawValue)); pool.selectItem(withTitle: target.pool.rawValue)
        let bank = NSPopUpButton(frame: NSRect(x: 140, y: 0, width: 120, height: 26))
        bank.addItems(withTitles: SidecarSendTarget.banks.map { "BANK \($0)" }); bank.selectItem(withTitle: "BANK \(target.bank)")
        [folder, pool, bank].forEach(accessory.addSubview)
        alert.accessoryView = accessory
        alert.addButton(withTitle: "Send"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = folder
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        target.folder = SidecarSendTarget.cleanFolder(folder.stringValue)
        guard target.folder != "/" else { showMessage("Pick a folder, e.g. \(SidecarDefaults.sendFolder)."); return nil }
        target.pool = SidecarSendTarget.Pool(rawValue: pool.titleOfSelectedItem ?? "") ?? .none
        target.bank = String(bank.titleOfSelectedItem?.last ?? "A")
        target.save(monitorDefaults)
        return target
    }

    @objc private func storageClicked() { showSidecarStorage(link: link) }
    @objc private func filesClicked() { showSidecarFiles(link: link) }
    @objc private func windowClicked() { showSidecarStatus(link: link) }

    @objc private func webClicked() {
        showNote("OPENING SIDECAR WEB…")
        SidecarWebPage.open(fallbackHost: link.host, opener: { NSWorkspace.shared.open($0) }) { [weak self] why in
            self?.showNote(why.map { $0.uppercased() })
            if why != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self, self.sender == nil else { return }
                    self.showNote(nil)
                }
            }
        }
    }

    private func showMessage(_ text: String) {
        let alert = NSAlert(); alert.messageText = "Sidecar"; alert.informativeText = text; alert.runModal()
    }
}

/// A `/status` as a Sidecar 0.4.4 sends it (trimmed), for the self-test and the offscreen render.
let sidecarSampleStatus = try! JSONDecoder().decode(SidecarStatus.self, from: Data(#"""
{"version":"0.4.4","uptime":12034,"ip":"169.254.61.60","streaming":true,"temp":64,"underruns":100,"cpu":{"mhz":1500},
"src":[{"m":"RYTM"},{"m":"RYTM"},{"m":"RYTM"},{"m":"RYTM"},{"m":"RYTM"},{"m":"WAVE"},{"m":"RYTM"},{"m":"RYTM"},{"m":"RYTM"},{"m":"RYTM"},{"m":"RYTM"},{"m":""}],"idle":{"asleepPct":[2,99,99,75]},"wifi":{"on":false},"rec":{"state":0,"vol":"SD","freeMB":3493,"totalMB":3831},
"fx":[{"type":"OFF"},{"type":"CLOUDSEED"}],"unknownKey":1}
"""#.utf8))

/// Self-test for the SDCR view's pure parts: status decoding, health judgement and the strip text.
func sidecarSelfTest() -> String {
    let status = sidecarSampleStatus
    precondition(status.coreLoads == [98, 1, 1, 25], "core load = 100 - asleep %")
    precondition(status.trackMachines.count == 12 && status.trackMachines[5] == "WAVE" && status.trackMachines[11] == "–", "12 tracks, empty → –")
    let rows = SidecarPanel.trackRows(status.trackMachines)
    precondition(rows.count == 6 && rows.first == .twin("BD", "RYTM", "SD", "RYTM"), "tracks two per row")
    precondition(status.cardText == "3.4 GB free of 3.7 GB", "card space from rec when /status has no stor")
    precondition(status.uptimeText == "3:20:34", "uptime h:mm:ss")
    precondition(SidecarHealth.judge(nil, previous: status) == .offline, "no answer = offline")
    precondition(SidecarHealth.judge(status, previous: status) == .ok, "healthy status")
    var later = status; later.underruns = 100 + SidecarDefaults.underrunBurst
    if case .warning = SidecarHealth.judge(later, previous: status) {} else { preconditionFailure("an underrun burst warns") }
    var hot = status; hot.temp = SidecarDefaults.hotCelsius
    if case .warning = SidecarHealth.judge(hot, previous: status) {} else { preconditionFailure("a hot Pi warns") }
    var stopped = status; stopped.streaming = false
    if case .warning = SidecarHealth.judge(stopped, previous: status) {} else { preconditionFailure("OB STOP warns") }
    precondition(SidecarPanel.stripText(status, health: .ok, host: "x", paired: true) == "SIDECAR 0.4.4 · 169.254.61.60 · up 3:20:34 · paired", "strip text")
    precondition(SidecarPanel.stripText(nil, health: .offline, host: "sidecar.local", paired: false) == "SIDECAR not found at sidecar.local", "offline strip")
    // Five header keys share the row beside the panel title (layoutRytm); every title must fit its key.
    let titleWidth = ("Analog Rytm MKII" as NSString).size(withAttributes: [.font: octaFont(25)]).width
    let keyWidth = min(120, (OctaMetrics.width - 2 * OctaMetrics.margin - titleWidth - 16) / CGFloat(RytmView.allCases.count) - 6)
    for view in RytmView.allCases {
        precondition((view.title as NSString).size(withAttributes: [.font: octaFont(15)]).width <= keyWidth - 8, "\(view.title) fits its header key")
    }
    return "PASS: Sidecar status decode, health, strip text, header keys fit"
}
