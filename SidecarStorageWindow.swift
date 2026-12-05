import Cocoa

/// Transfers this app runs against the Sidecar, and the drives it must not touch (being ejected or ejected).
/// Sidecar tracks no open files, so the app keeps its own list to name busy drives and to refuse new work.
final class SidecarTransfers {
    static let shared = SidecarTransfers()
    private(set) var active: [SidecarTransfer] = []
    /// Volumes with an eject in flight or confirmed: no new transfer may start on them.
    private(set) var closed: Set<String> = []

    /// Registers a transfer; false (and nothing registered) when its drive is closed.
    func begin(_ transfer: SidecarTransfer) -> Bool {
        guard !closed.contains(transfer.volume) else { return false }
        active.append(transfer)
        return true
    }
    func end(_ transfer: SidecarTransfer) { active.removeAll { $0 == transfer } }
    func close(_ volume: String) { closed.insert(volume) }
    /// The drive is mounted again (rescan / replug): new work may use it.
    func reopen(_ volume: String) { closed.remove(volume) }
}

/// STORAGE: every drive Sidecar reports, what uses it, USB eject done by the Pi, and the SD-card removal guide.
/// Drive actions, the system card and device power are separate boxes so an eject is never mistaken for shutdown.
final class SidecarStorageWindowController: NSWindowController {
    private let link: SidecarLink
    private let drivesStack = NSStackView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private var ejecting: String?
    private var quietSince: Date?
    private var guide: NSAlert?

    init(link: SidecarLink) {
        self.link = link
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Sidecar Storage"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SidecarStorageWindow")
        super.init(window: window)
        buildViews()
        NotificationCenter.default.addObserver(self, selector: #selector(linkUpdated), name: SidecarLink.didUpdate, object: link)
        link.start()
        render()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func buildViews() {
        drivesStack.orientation = .vertical
        drivesStack.alignment = .leading
        drivesStack.spacing = 12
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        let power = section("SIDECAR POWER", [
            label("Sidecar 0.4.4 has no shut-down or restart command: the Pi keeps running until its power is unplugged. "
                  + "To take the microSD card out, use “Remove the SD card…” on the card above; it checks that nothing is "
                  + "recording, transferring or waiting to be written first.", size: 12, color: .secondaryLabelColor)])
        let column = NSStackView(views: [drivesStack, power, message])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 16
        column.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        content.addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: content.topAnchor), column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            column.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
            drivesStack.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32),
            power.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32),
            message.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32)])
        window?.contentView = content
    }

    // MARK: Showing

    @objc private func linkUpdated() {
        trackQuiet()
        render()
    }

    /// Starts or ends the run of polls in which Sidecar reports nothing unwritten (for the card-removal check).
    private func trackQuiet() {
        if SidecarStorage.nothingUnwritten(link.status) { quietSince = quietSince ?? Date() } else { quietSince = nil }
    }

    private func render() {
        guard let status = link.status else {
            drivesStack.setViews([label("Sidecar is not answering at \(link.host). Connect the Pi's Ethernet cable to this Mac.",
                                        size: 13, color: .secondaryLabelColor)], in: .top)
            return
        }
        for drive in SidecarStorage.drives(status, transfers: SidecarTransfers.shared.active) where drive.state == "mounted" {
            if ejecting != drive.name { SidecarTransfers.shared.reopen(drive.name) }
        }
        let views = SidecarStorage.drives(status, transfers: SidecarTransfers.shared.active).map { card($0, status: status) }
        drivesStack.setViews(views.isEmpty ? [label("Sidecar reports no storage.", size: 13, color: .secondaryLabelColor)] : views, in: .top)
        for view in views { view.widthAnchor.constraint(equalTo: drivesStack.widthAnchor).isActive = true }
    }

    private func card(_ drive: SidecarDrive, status: SidecarStatus) -> NSView {
        let volume = status.stor?.vols?.first { $0.name == drive.name }
        var title = drive.title
        if drive.kind == .systemCard { title += "   ·   SYSTEM / BOOT CARD" }
        var rows: [NSView] = [label(title, size: 14, color: .labelColor, bold: true)]
        var facts = ["Sidecar id \(drive.name)"]
        if let model = drive.model, !model.isEmpty { facts.append(drive.kind == .usb ? "USB id \(model)" : model) }
        if let fs = drive.filesystem { facts.append(fs) }
        if let link = drive.link, !link.isEmpty { facts.append(link) }
        rows.append(label(facts.joined(separator: " · "), size: 12, color: .secondaryLabelColor))
        if let total = drive.totalMB, let free = drive.freeMB {
            rows.append(label("\(gb(total - free)) used · \(gb(free)) free · \(gb(total)) total (free space as counted at mount)",
                              size: 12, color: .labelColor))
        }
        rows.append(label(SidecarStorage.stateText(drive, why: volume?.why), size: 12, color: drive.state == "ejected" ? .systemGreen : .labelColor))
        if drive.kind == .systemCard {
            rows.append(label("This card contains the running system. It cannot be ejected; shut Sidecar down (unplug its power) before removing it.",
                              size: 12, color: .secondaryLabelColor))
        }
        if drive.pulls > 0 { rows.append(label("Pulled without eject \(drive.pulls)× since start.", size: 12, color: .systemOrange)) }
        if let err = volume?.err, !err.isEmpty { rows.append(label("Device error: \(err)", size: 12, color: .systemRed)) }
        for user in drive.users { rows.append(label(user, size: 12, color: .systemOrange)) }
        if ejecting == drive.name { rows.append(label("Ejecting… waiting for Sidecar to confirm.", size: 12, color: .systemYellow)) }
        let keys = drive.actions.map { action -> NSButton in
            let key = NSButton(title: actionTitle(action), target: self, action: #selector(actionClicked(_:)))
            key.identifier = NSUserInterfaceItemIdentifier("\(drive.name)|\(actionId(action))")
            key.bezelStyle = .rounded
            let blocked = drive.unavailable[action] ?? (ejecting != nil && action == .eject ? "Another eject is running." : nil)
            key.isEnabled = blocked == nil
            key.toolTip = blocked
            return key
        }
        if !keys.isEmpty { rows.append(NSStackView(views: keys)) }
        for (action, why) in drive.unavailable where drive.actions.contains(action) && drive.users.isEmpty {
            rows.append(label("\(actionTitle(action)) unavailable: \(why)", size: 12, color: .secondaryLabelColor))
        }
        return section(nil, rows)
    }

    private func actionTitle(_ action: SidecarDrive.Action) -> String {
        switch action {
        case .eject: return "Eject"
        case .rescan: return "Rescan drives"
        case .removeCardGuide: return "Remove the SD card…"
        }
    }
    private func actionId(_ action: SidecarDrive.Action) -> String {
        switch action { case .eject: return "eject"; case .rescan: return "rescan"; case .removeCardGuide: return "card" }
    }

    // MARK: Actions

    @objc private func actionClicked(_ sender: NSButton) {
        let parts = (sender.identifier?.rawValue ?? "").split(separator: "|").map(String.init)
        guard parts.count == 2 else { return }
        switch parts[1] {
        case "eject": confirmEject(parts[0])
        case "rescan": rescan()
        case "card": showCardGuide()
        default: break
        }
    }

    private func confirmEject(_ volume: String) {
        guard link.isPaired else { return say("Ejecting needs this Mac to be paired: press PAIR in the SDCR view.") }
        guard let status = link.status, let drive = SidecarStorage.drives(status, transfers: SidecarTransfers.shared.active).first(where: { $0.name == volume }) else { return }
        // Re-check at the moment of the click: the recorder may have started since the window drew.
        if let why = drive.unavailable[.eject] { return say("Not ejected: \(why)") }
        let alert = NSAlert()
        alert.messageText = "Eject \(drive.title)?"
        alert.informativeText = "Sidecar unmounts the drive itself. It refuses while its recorder or speed test uses the drive, "
            + "and cancels a project bundle job on it. Remove the drive only after this window says Sidecar confirmed it."
        alert.addButton(withTitle: "Eject"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ejecting = volume
        SidecarTransfers.shared.close(volume)
        render()
        link.eject(volume: volume) { [weak self] reply in self?.ejectReplied(volume, reply) }
    }

    /// The device answered (or not); judge the outcome only from the next /status read after the reply.
    private func ejectReplied(_ volume: String, _ reply: SidecarStorage.EjectReply?) {
        guard reply?.ok == true else { return finishEject(volume, SidecarStorage.ejectOutcome(reply: reply, after: nil)) }
        // A poll answered sooner may have been sent before the eject; only one arriving a full request timeout after
        // the reply was certainly asked after it.
        let repliedAt = Date()
        var token: NSObjectProtocol?
        let timeout = DispatchWorkItem { [weak self] in
            if let token { NotificationCenter.default.removeObserver(token) }
            self?.finishEject(volume, SidecarStorage.ejectOutcome(reply: reply, after: nil))
        }
        token = NotificationCenter.default.addObserver(forName: SidecarLink.didUpdate, object: link, queue: .main) { [weak self] _ in
            guard let self, Date().timeIntervalSince(repliedAt) >= SidecarDefaults.requestTimeout else { return }
            timeout.cancel()
            if let token { NotificationCenter.default.removeObserver(token) }
            let after = self.link.status?.stor?.vols?.first { $0.name == volume }
            self.finishEject(volume, SidecarStorage.ejectOutcome(reply: reply, after: after))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SidecarDefaults.requestTimeout * 3, execute: timeout)
    }

    private func finishEject(_ volume: String, _ outcome: SidecarStorage.EjectOutcome) {
        ejecting = nil
        switch outcome {
        case .confirmed(let msg):
            say("\(volume): Sidecar confirms the drive is ejected (\(msg)). You can remove it now.")
        case .refused(let why):
            SidecarTransfers.shared.reopen(volume)
            say("\(volume) not ejected: \(why)")
        case .unconfirmed(let why):
            // Keep the drive closed to new work: its state is unknown.
            say("\(volume): the device could not confirm safe removal. \(why)")
        }
        render()
    }

    private func rescan() {
        guard link.isPaired else { return say("Rescanning needs this Mac to be paired: press PAIR in the SDCR view.") }
        link.rescanDrives { [weak self] sent in
            self?.say(sent ? "Rescan asked; a drive that is still plugged in reappears on the next status." : "Rescan request did not reach Sidecar.")
        }
    }

    /// The SD card removal guide: live blockers, then the unplug instructions once nothing is pending.
    private func showCardGuide() {
        let check = SidecarStorage.cardRemovalCheck(link.status, transfers: SidecarTransfers.shared.active, quietSince: quietSince, now: Date())
        let alert = NSAlert()
        alert.messageText = "Remove the SD card"
        if check.ready {
            alert.informativeText = "Sidecar reports nothing recording, no job or transfer running, and no settings waiting to be written "
                + "(checked for \(Int(SidecarStorage.settleSeconds)) s).\n\nSidecar 0.4.4 cannot shut itself down, so the app cannot "
                + "confirm the card is idle after this moment. Sidecar audio and this connection stop when you:\n"
                + "1. Unplug the Pi's power.\n2. Wait until its LEDs are off.\n3. Remove the card.\n\n"
                + "Sidecar writes its files whole and swaps them in, so a power cut keeps what it has saved; an edit made in the last second may be lost."
        } else if !check.blockers.isEmpty {
            alert.informativeText = "Not yet. Stop these first, using their own controls:\n• " + check.blockers.joined(separator: "\n• ")
        } else {
            alert.informativeText = "Waiting for Sidecar to report nothing unwritten for \(Int(SidecarStorage.settleSeconds)) s. Open this again in a moment."
        }
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: Building blocks

    private func say(_ text: String) {
        message.stringValue = text
        message.textColor = .labelColor
    }

    private func gb(_ mb: Int) -> String { mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB" }

    private func label(_ text: String, size: CGFloat, color: NSColor, bold: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        field.textColor = color
        field.preferredMaxLayoutWidth = 560
        return field
    }

    /// A rounded card holding `rows`, sized by its contents.
    private func section(_ title: String?, _ rows: [NSView]) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        card.layer?.borderColor = NSColor(white: 0.3, alpha: 1).cgColor
        card.layer?.borderWidth = 1
        card.layer?.cornerRadius = 8
        let stack = NSStackView(views: (title.map { [label($0, size: 12, color: .secondaryLabelColor, bold: true)] } ?? []) + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor), stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor), stack.trailingAnchor.constraint(equalTo: card.trailingAnchor)])
        return card
    }
}

private var sidecarStorageController: SidecarStorageWindowController?

/// Shows the Sidecar Storage window, creating it on first use.
func showSidecarStorage(link: SidecarLink) {
    let controller = sidecarStorageController ?? SidecarStorageWindowController(link: link)
    sidecarStorageController = controller
    controller.showWindow(nil)
    controller.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
}

/// `--render-sidecar-storage <host> <png>`: draws the Storage window from a (fake) Sidecar at `host` offscreen, for
/// checking the layout without the real Pi.
func sidecarStorageRender(host: String, to url: URL) {
    _ = NSApplication.shared
    let defaults = UserDefaults(suiteName: "sidecar-storage-render")!
    defaults.set(host, forKey: SidecarDefaults.hostKey)
    let link = SidecarLink(defaults: defaults)
    let controller = SidecarStorageWindowController(link: link)
    let deadline = Date().addingTimeInterval(6)
    while link.status == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    guard let view = controller.window?.contentView else { return }
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
    print(link.status.map { "rendered \(SidecarStorage.drives($0).count) drives" } ?? "rendered the offline state")
}
