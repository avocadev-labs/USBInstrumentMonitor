import Cocoa

/// The Sidecar window: the web page's 12 tabs, natively. STATUS is complete (tiles, tracks, Wi-Fi, access, MIDI bridge,
/// SD card speed, storage, read-only); FILES opens the Files window; the other tabs come in later updates and offer
/// the web page meanwhile. It reads the app's one Sidecar link and never writes to the Pi.
final class SidecarStatusWindowController: NSWindowController {
    static let tabs = ["Status", "Sound", "Send FX", "LFO", "Record", "User machines", "Pool", "Presets", "Project", "Files",
                       "Log & console", "About"]
    private let link: SidecarLink
    private var log = SidecarLogStats()
    private var loadingLog = false
    private let header = NSTextField(labelWithString: "")
    private let boxesLabel = NSTextField(labelWithString: "")
    private let tabControl = NSSegmentedControl()
    private let content = NSStackView()
    private var tab = 0

    private static let ground = NSColor(white: 0.07, alpha: 1), card = NSColor(white: 0.12, alpha: 1), edge = NSColor(white: 0.24, alpha: 1)
    private static let soft = NSColor(white: 0.66, alpha: 1), good = NSColor.systemGreen, bad = NSColor.systemRed

    init(link: SidecarLink) {
        self.link = link
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Sidecar"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Self.ground
        window.minSize = NSSize(width: 760, height: 480)
        super.init(window: window)
        build(in: window)
        NotificationCenter.default.addObserver(self, selector: #selector(linkUpdated), name: SidecarLink.didUpdate, object: link)
        link.start()
        render()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Building

    private func build(in window: NSWindow) {
        header.font = .systemFont(ofSize: 13); header.textColor = Self.soft
        boxesLabel.font = .systemFont(ofSize: 12); boxesLabel.textColor = Self.soft
        tabControl.segmentCount = Self.tabs.count
        for (index, name) in Self.tabs.enumerated() { tabControl.setLabel(name, forSegment: index) }
        tabControl.selectedSegment = 0; tabControl.target = self; tabControl.action = #selector(tabChosen)
        tabControl.segmentStyle = .rounded
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 14
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 20, right: 16)
        let document = FlippedStack(); document.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView(); scroll.documentView = document; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        document.translatesAutoresizingMaskIntoConstraints = false
        let top = NSStackView(views: [header, boxesLabel, tabControl]); top.orientation = .vertical; top.alignment = .leading; top.spacing = 8
        top.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 4, right: 16)
        let root = NSStackView(views: [top, scroll]); root.orientation = .vertical; root.alignment = .leading; root.spacing = 0
        root.wantsLayer = true; root.layer?.backgroundColor = Self.ground.cgColor
        window.contentView = root
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor), content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor), content.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
    }

    // MARK: Showing

    @objc private func linkUpdated() {
        guard window?.isVisible == true else { return }
        render()
        loadLog()
    }

    /// The engine, Overbridge and USB-C lines come from the log, as on the web page; read from where the last read ended.
    private func loadLog() {
        guard tab == 0, !loadingLog else { return }
        loadingLog = true
        link.getData("/log?since=\(log.cursor)") { [weak self] result in
            guard let self else { return }
            self.loadingLog = false
            if case .success(let data) = result { self.log.absorb(String(decoding: data, as: UTF8.self)); self.render() }
        }
    }

    @objc private func tabChosen() {
        if Self.tabs[tabControl.selectedSegment] == "Files" { showSidecarFiles(link: link); tabControl.selectedSegment = tab; return }
        tab = tabControl.selectedSegment
        render()
    }

    private func render() {
        guard let s = link.status else {
            header.stringValue = "Sidecar not found at \(link.host) — is the Pi on and the Ethernet cable in?"
            boxesLabel.stringValue = ""
            setContent([])
            return
        }
        header.stringValue = SidecarStatusPage.header(s)
        boxesLabel.stringValue = SidecarStatusPage.boxes(s).map { "\($0.name): \($0.state)" }.joined(separator: "    ")
        if tab != 0 { return setContent([comingLater(Self.tabs[tab])]) }
        var views: [NSView] = []
        let tiles = SidecarStatusPage.tiles(s, log: log).map(tileView)
        for start in stride(from: 0, to: tiles.count, by: 5) { views.append(row(Array(tiles[start..<min(start + 5, tiles.count)]))) }
        views.append(section("RYTM TRACKS (SRC)", [row(zip(sidecarTrackNames, s.trackMachines).map(trackCell), spacing: 6)]))
        views.append(section("WI-FI", [rows(SidecarStatusPage.wifiRows(s))]))
        views.append(section("ACCESS", [rows(SidecarStatusPage.accessRows(s, paired: link.isPaired))]))
        let bridge = SidecarStatusPage.bridgeRows(s)
        if !bridge.isEmpty { views.append(section("RYTM MIDI BRIDGE", [rows(bridge)])) }
        let sdtest = SidecarStatusPage.sdTestRows(s)
        if !sdtest.isEmpty { views.append(section("SD CARD SPEED", [rows(sdtest)])) }
        views.append(section("STORAGE", [rows(SidecarStatusPage.storageRows(s))]))
        views.append(note("Read-only for now: changing Wi-Fi, pairing, the bridge and the tests comes in a later update; "
                          + "until then use the web page."))
        setContent(views)
    }

    private func setContent(_ views: [NSView]) {
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach(content.addArrangedSubview)
    }

    // MARK: Pieces

    private func text(_ string: String, size: CGFloat, color: NSColor = .labelColor, weight: NSFont.Weight = .regular, mono: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: string)
        field.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    private func card(_ views: [NSView], width: CGFloat? = nil) -> NSView {
        let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = Self.card.cgColor; stack.layer?.borderColor = Self.edge.cgColor
        stack.layer?.borderWidth = 1; stack.layer?.cornerRadius = 6
        if let width { stack.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return stack
    }

    private func tileView(_ tile: SidecarTile) -> NSView {
        let tone = tile.tone == .good ? Self.good : tile.tone == .bad ? Self.bad : NSColor.labelColor
        return card([text(tile.title, size: 12, color: Self.soft, weight: .semibold),
                     text(tile.value, size: 20, color: tone, weight: .semibold),
                     text(tile.detail.joined(separator: "\n"), size: 12, color: Self.soft, mono: true)], width: 170)
    }

    private func trackCell(_ track: String, _ machine: String) -> NSView {
        let ours = machine != "RYTM" && machine != "–"
        let cell = card([text(track, size: 12, color: Self.soft), text(machine, size: 12, color: .labelColor, weight: ours ? .bold : .regular)], width: 62)
        (cell as? NSStackView)?.alignment = .centerX
        return cell
    }

    private func row(_ views: [NSView], spacing: CGFloat = 10) -> NSView {
        let stack = NSStackView(views: views); stack.orientation = .horizontal; stack.alignment = .top; stack.spacing = spacing
        return stack
    }

    private func rows(_ items: [SidecarStatusRow]) -> NSView {
        let grid = NSGridView(views: items.map { [text($0.label, size: 13, color: Self.soft), text($0.value, size: 13)] })
        grid.columnSpacing = 18; grid.rowSpacing = 8
        grid.column(at: 0).width = 130
        return grid
    }

    private func section(_ title: String, _ views: [NSView]) -> NSView {
        let box = card([text(title, size: 12, color: Self.soft, weight: .semibold)] + views)
        box.widthAnchor.constraint(equalToConstant: 900).isActive = true
        return box
    }

    private func note(_ string: String) -> NSView { text(string, size: 12, color: Self.soft) }

    private func comingLater(_ name: String) -> NSView {
        let open = NSButton(title: "Open \(name) on the web page", target: self, action: #selector(openWeb))
        return card([text(name, size: 20, weight: .semibold),
                     text("This tab is not in the app yet; it is next in line. Meanwhile it is on the Sidecar's web page.", size: 13, color: Self.soft),
                     open], width: 900)
    }

    @objc private func openWeb() {
        let anchor = Self.tabs[tab].lowercased().replacingOccurrences(of: " & ", with: "").replacingOccurrences(of: " ", with: "")
        if let url = URL(string: "http://\(link.host)/#\(anchor)") { NSWorkspace.shared.open(url) }
    }
}

/// `--render-sidecar-status <host> <png>`: draws the Sidecar window's Status page from the Sidecar at `host` (real or
/// fake) offscreen, after the first status and log arrive, for checking the layout. Reads only.
func sidecarStatusRender(host: String, to url: URL) {
    _ = NSApplication.shared
    let defaults = UserDefaults(suiteName: "sidecar-status-render")!
    defaults.set(host, forKey: SidecarDefaults.hostKey)
    let link = SidecarLink(defaults: defaults)
    let controller = SidecarStatusWindowController(link: link)
    controller.window?.orderBack(nil)
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    guard let view = controller.window?.contentView else { return }
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
    print(link.status == nil ? "rendered the offline state" : "rendered the Status page")
}

/// A document view that lays out from the top, for the scroll view.
private final class FlippedStack: NSView { override var isFlipped: Bool { true } }

private var sidecarStatusController: SidecarStatusWindowController?

/// Opens (or brings forward) the Sidecar window.
func showSidecarStatus(link: SidecarLink) {
    let controller = sidecarStatusController ?? SidecarStatusWindowController(link: link)
    sidecarStatusController = controller
    controller.showWindow(nil)
    controller.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
}
