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

/// The Rytm panel's SDCR view: the Sidecar's status at a glance (stream, CPU, temperature, voices, card) and pairing.
/// It reads the Pi's web API through `SidecarLink`; nothing here changes a sound or the Rytm.
final class SidecarPanel: NSObject {
    let view = NSView()
    private let link: SidecarLink
    private let strip = NSTextField(labelWithString: "")
    private let streamScreen = SidecarScreen(), voiceScreen = SidecarScreen(), cardScreen = SidecarScreen()
    private var pairKey: NSButton!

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
        for (index, (screen, title)) in zip(screens, ["STREAM", "VOICES", "CARD"]).enumerated() {
            screen.title = title
            view.addSubview(screen)
            screen.frame = box(m.margin + CGFloat(index) * (width + gap), m.screensTop, width, m.screenHeight)
        }
        pairKey = key("PAIR", #selector(pairClicked))
        pairKey.toolTip = "Pair this Mac with the 8-digit code on the Rytm's screen (UP + YES › SIDECAR MENU › WEB UI)"
        pairKey.frame = box(m.margin, m.keysTop, 120, 40)
        let web = key("WEB PAGE", #selector(webClicked))
        web.toolTip = "Open the Sidecar's own web page in the browser"
        web.frame = box(m.margin + 126, m.keysTop, 140, 40)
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
        strip.stringValue = octaPixelText(Self.stripText(status, health: health, host: link.host, paired: link.isPaired))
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
        voiceScreen.rows = zip(sidecarVoiceTracks, s.voiceMachines).map { .pair($0, $1) }
        cardScreen.rows = [
            .pair("FREE", s.cardText ?? "–"),
            .pair("WIFI", s.wifi?.connected == true ? "connected" : (s.wifi?.on == true ? "on" : "off")),
            .pair("REC", s.rec?.state == 0 ? "idle" : (s.rec?.take ?? "recording")),
            .pair("FX1", s.fx?.first?.type ?? "–"),
            .pair("FX2", s.fx?.dropFirst().first?.type ?? "–"),
            .pair("PAIR", link.isPaired ? "paired" : "not paired")
        ]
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

    @objc private func webClicked() {
        if let url = URL(string: "http://\(link.host)") { NSWorkspace.shared.open(url) }
    }

    private func showMessage(_ text: String) {
        let alert = NSAlert(); alert.messageText = "Sidecar"; alert.informativeText = text; alert.runModal()
    }
}

/// A `/status` as a Sidecar 0.4.4 sends it (trimmed), for the self-test and the offscreen render.
let sidecarSampleStatus = try! JSONDecoder().decode(SidecarStatus.self, from: Data(#"""
{"version":"0.4.4","uptime":12034,"ip":"169.254.61.60","streaming":true,"temp":64,"underruns":100,"cpu":{"mhz":1500},
"machines":["PLAITS","-","","DSPS","JUNO","-","-","-"],"idle":{"asleepPct":[2,99,99,75]},"wifi":{"on":false},"rec":{"state":0},
"fx":[{"type":"OFF"},{"type":"CLOUDSEED"}],"stor":{"vols":[{"name":"SD","totalMB":3831,"freeMB":3493}]},"unknownKey":1}
"""#.utf8))

/// Self-test for the SDCR view's pure parts: status decoding, health judgement and the strip text.
func sidecarSelfTest() -> String {
    let status = sidecarSampleStatus
    precondition(status.coreLoads == [98, 1, 1, 25], "core load = 100 - asleep %")
    precondition(status.voiceMachines == ["PLAITS", "–", "–", "DSPS", "JUNO", "–", "–", "–"], "empty voices show –")
    precondition(status.cardText == "3.4 GB free of 3.7 GB", "card space in GB")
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
