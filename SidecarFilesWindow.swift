import Cocoa
import UniformTypeIdentifiers

/// FILES: the Sidecar's card and drives. Browse, shortcuts, hidden/sort, new folder, rename, download, recursive
/// upload (SD card only, as the firmware allows), POOL add, and batch delete with Finder selection (click, ⌘-click,
/// Shift-click, ⌘A / Select All, Select None). Deletes are permanent on Sidecar; protected entries are never sent.
final class SidecarFilesWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let link: SidecarLink
    private var ops: SidecarFileOps { SidecarFileOps(link: link) }
    private var folder = "/Samples"
    private var listing: SidecarListing?
    fileprivate var rows: [SidecarListing.Entry] = []
    private var busy = false { didSet { updateKeys() } }

    fileprivate let table = NSTableView()
    private let pathField = NSTextField(labelWithString: "")
    private let statusLine = NSTextField(wrappingLabelWithString: "")
    private let hidden = NSButton(checkboxWithTitle: "Show hidden", target: nil, action: nil)
    private let sort = NSSegmentedControl(labels: ["Name", "Date"], trackingMode: .selectOne, target: nil, action: nil)
    private let bank = NSPopUpButton()
    private var writeKeys: [NSButton] = []
    private var deleteKey: NSButton!

    init(link: SidecarLink) {
        self.link = link
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Sidecar Files"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SidecarFilesWindow")
        super.init(window: window)
        buildViews()
        open(folder)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Building

    private func key(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func buildViews() {
        let goTo = NSPopUpButton()
        goTo.addItem(withTitle: "Go to…")
        for shortcut in SidecarFiles.shortcuts { goTo.addItem(withTitle: shortcut.title) }
        goTo.target = self; goTo.action = #selector(goToChosen(_:))
        hidden.target = self; hidden.action = #selector(redraw)
        sort.selectedSegment = 0; sort.target = self; sort.action = #selector(redraw)
        bank.addItems(withTitles: SidecarSendTarget.banks.map { "POOL bank \($0)" })
        let newFolder = key("New Folder", #selector(newFolderClicked))
        let upload = key("Upload…", #selector(uploadClicked))
        let rename = key("Rename…", #selector(renameClicked))
        let download = key("Download…", #selector(downloadClicked))
        let pool = key("Add to POOL", #selector(poolClicked))
        writeKeys = [newFolder, upload, rename]
        deleteKey = key("Delete Selected (0)", #selector(deleteClicked))
        deleteKey.contentTintColor = .systemRed
        let top = NSStackView(views: [goTo, key("Up", #selector(upClicked)), pathField, key("Refresh", #selector(refreshClicked)), hidden, sort])
        let actions = NSStackView(views: [newFolder, upload, rename, download, pool, bank])
        let selection = NSStackView(views: [key("Select All", #selector(selectAllClicked)), key("Select None", #selector(selectNoneClicked)), deleteKey])

        for (id, title, width) in [("name", "Name", 380.0), ("date", "Date", 150.0), ("size", "Size", 110.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width
            table.addTableColumn(column)
        }
        table.allowsMultipleSelection = true
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(rowDoubleClicked)
        table.registerForDraggedTypes([.fileURL])
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        statusLine.textColor = .secondaryLabelColor
        statusLine.font = .systemFont(ofSize: 12)
        let hint = NSTextField(labelWithString: "Drop files or folders here to upload (SD card only). Deleting is permanent: Sidecar keeps no trash.")
        hint.textColor = .tertiaryLabelColor; hint.font = .systemFont(ofSize: 11)

        let column = NSStackView(views: [top, actions, selection, scroll, statusLine, hint])
        column.orientation = .vertical; column.alignment = .leading; column.spacing = 8
        column.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        column.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: content.topAnchor), column.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor), column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 260),
            statusLine.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24)])
        window?.contentView = content
    }

    // MARK: Listing

    private func open(_ path: String) {
        folder = path
        refresh()
    }

    private func refresh(keeping keep: Set<String> = [], note: String? = nil) {
        guard !busy else { return }
        ops.list(folder) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let listing):
                self.folder = listing.path
                self.listing = listing
                self.redraw()
                let indexes = IndexSet(self.rows.indices.filter { keep.contains(self.rows[$0].n) })
                self.table.selectRowIndexes(indexes, byExtendingSelection: false)
                self.say(note ?? self.summary())
            case .failure(.device(let text)):
                self.say(text.localizedCaseInsensitiveContains("not paired") ? "Not paired: press PAIR in the SDCR view first." : "Cannot list \(self.folder): \(text)")
            case .failure:
                self.say("Sidecar is not answering at \(self.link.host).")
            }
            self.updateKeys()
        }
    }

    @objc private func redraw() {
        rows = SidecarFiles.sorted(listing?.entries ?? [], byDate: sort.selectedSegment == 1, showHidden: hidden.state == .on)
        pathField.stringValue = folder
        table.reloadData()
        updateKeys()
    }

    private func summary() -> String {
        var text = "\(rows.count) item\(rows.count == 1 ? "" : "s") in \(folder)"
        if let free = listing?.free, let total = listing?.total { text += " · \(bytes(free)) free of \(bytes(total))" }
        if listing?.more == true { text += " · Sidecar shortened this listing" }
        if !SidecarFiles.writable(folder) { text += " · a drive: Sidecar allows only download and delete here" }
        return text
    }

    private var selectedEntries: [SidecarListing.Entry] { table.selectedRowIndexes.map { rows[$0] } }

    private func updateKeys() {
        let count = table.selectedRowIndexes.count
        deleteKey.title = "Delete Selected (\(count))"
        deleteKey.isEnabled = count > 0 && !busy
        for key in writeKeys { key.isEnabled = !busy && SidecarFiles.writable(folder) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = rows[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "name": text = (entry.isFolder ? "▸ " : "") + entry.n + (entry.isProtected ? "  🔒" : "")
        case "date": text = entry.t ?? ""
        default: text = entry.isFolder ? "" : bytes(entry.s ?? 0)
        }
        let field = NSTextField(labelWithString: text)
        field.toolTip = entry.isProtected ? "Protected by Sidecar: never renamed or deleted" : nil
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateKeys() }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        SidecarFiles.writable(folder) && !busy ? .copy : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        upload(urls)
        return !urls.isEmpty
    }

    @objc private func rowDoubleClicked() {
        guard table.clickedRow >= 0, rows[table.clickedRow].isFolder else { return }
        open(SidecarFiles.join(folder, rows[table.clickedRow].n))
    }

    // MARK: Navigation

    @objc private func goToChosen(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem - 1
        sender.selectItem(at: 0)
        guard SidecarFiles.shortcuts.indices.contains(index) else { return }
        let shortcut = SidecarFiles.shortcuts[index]
        guard shortcut.make else { return open(shortcut.path) }
        // The Pi page makes these when missing; do the same, then open.
        ops.change("mkdir", ["path": shortcut.path, "p": "1"]) { [weak self] _ in self?.open(shortcut.path) }
    }
    @objc private func upClicked() { open(SidecarFiles.parent(folder)) }
    @objc private func refreshClicked() { refresh(keeping: Set(selectedEntries.map(\.n))) }
    @objc private func selectAllClicked() { table.selectAll(nil) }
    @objc private func selectNoneClicked() { table.deselectAll(nil) }

    // MARK: Changes

    @objc private func newFolderClicked() {
        guard let name = ask("New folder in \(folder)", value: "") else { return }
        guard let valid = SidecarFiles.validName(name) else { return say("“\(name)” cannot be a folder name on the card.") }
        ops.change("mkdir", ["path": SidecarFiles.join(folder, valid)]) { [weak self] reply in
            self?.refresh(keeping: [valid], note: self?.outcome(reply, done: "Made \(valid)."))
        }
    }

    @objc private func renameClicked() {
        guard let entry = selectedEntries.first, selectedEntries.count == 1 else { return say("Select one item to rename.") }
        guard !entry.isProtected else { return say("\(entry.n) is protected by Sidecar.") }
        guard let name = ask("Rename \(entry.n)", value: entry.n), name != entry.n else { return }
        guard let valid = SidecarFiles.validName(name) else { return say("“\(name)” cannot be a name on the card.") }
        ops.change("mv", ["path": SidecarFiles.join(folder, entry.n), "to": SidecarFiles.join(folder, valid)]) { [weak self] reply in
            self?.refresh(keeping: [valid], note: self?.outcome(reply, done: "Renamed to \(valid)."))
        }
    }

    /// Confirms with the count, every path, permanence and protected items; deletes one by one; reports each failure.
    @objc private func deleteClicked() {
        let plan = SidecarFiles.deletePlan(folder: folder, selected: selectedEntries)
        guard !plan.deletable.isEmpty else {
            return say(plan.protected.isEmpty ? "Nothing selected." : "Only protected items are selected: Sidecar keeps them.")
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(plan.deletable.count) item\(plan.deletable.count == 1 ? "" : "s") from the Sidecar?"
        var info = "This is permanent: Sidecar has no trash, and nothing can be recovered."
        if plan.folders > 0 { info += " Folders are deleted only when empty." }
        info += " POOL rows that use these files will show MISSING."
        if !plan.protected.isEmpty { info += "\n\nKept (protected by Sidecar): " + plan.protected.joined(separator: ", ") }
        alert.informativeText = info
        alert.accessoryView = pathList(plan.deletable)
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete \(plan.deletable.count)")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        busy = true
        ops.delete(plan.deletable, progress: { [weak self] index in
            self?.say("Deleting \(index + 1) of \(plan.deletable.count)…")
        }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            let failedNames = Set(result.failed.map { ($0.path as NSString).lastPathComponent })
            let note = "Deleted \(result.deleted.count) of \(plan.deletable.count)" + (result.failed.isEmpty ? "." : "; \(result.failed.count) not deleted.")
            self.refresh(keeping: failedNames, note: note)
            guard !result.failed.isEmpty else { return }
            let report = NSAlert()
            report.messageText = "\(result.failed.count) item\(result.failed.count == 1 ? "" : "s") could not be deleted"
            report.informativeText = "Deleted \(result.deleted.count) of \(plan.deletable.count). These are still on the Sidecar:"
            report.accessoryView = self.pathList(result.failed.map { "\($0.path) — \($0.why)" })
            report.runModal()
        }
    }

    @objc private func uploadClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.message = "Files or folders to upload into \(folder) (folders keep their structure)"
        guard panel.runModal() == .OK else { return }
        upload(panel.urls)
    }

    private func upload(_ urls: [URL]) {
        guard SidecarFiles.writable(folder) else { return say("Sidecar only writes to its SD card; open a card folder first.") }
        let plan = SidecarFiles.uploadPlan(urls, into: folder)
        guard !plan.files.isEmpty || !plan.folders.isEmpty else { return say("Nothing to upload.") }
        busy = true
        ops.upload(plan, progress: { [weak self] index, remote, fraction in
            self?.say("Uploading \(index + 1) of \(plan.files.count): \(remote) · \(Int(fraction * 100)) %")
        }) { [weak self] failed in
            guard let self else { return }
            self.busy = false
            var note = "Uploaded \(plan.files.count - failed.count) of \(plan.files.count) file\(plan.files.count == 1 ? "" : "s")"
            if !plan.skipped.isEmpty { note += "; skipped \(plan.skipped.count) (junk or links)" }
            self.refresh(note: note + ".")
            guard !failed.isEmpty else { return }
            let report = NSAlert()
            report.messageText = "\(failed.count) file\(failed.count == 1 ? "" : "s") not uploaded"
            report.accessoryView = self.pathList(failed.map { "\($0.0) — \($0.1)" })
            report.runModal()
        }
    }

    @objc private func downloadClicked() {
        let files = selectedEntries.filter { !$0.isFolder }
        guard !files.isEmpty else { return say("Select files to download (folders are not downloaded).") }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = "Download Here"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        busy = true
        var failed: [String] = []
        func next(_ index: Int) {
            guard index < files.count else {
                busy = false
                return say(failed.isEmpty ? "Downloaded \(files.count) file\(files.count == 1 ? "" : "s") to \(target.path)."
                                          : "Downloaded \(files.count - failed.count) of \(files.count). Failed: " + failed.joined(separator: "; "))
            }
            let entry = files[index]
            ops.download(SidecarFiles.join(folder, entry.n), size: entry.s ?? 0, to: target.appendingPathComponent(entry.n), progress: { [weak self] fraction in
                self?.say("Downloading \(index + 1) of \(files.count): \(entry.n) · \(Int(fraction * 100)) %")
            }) { error in
                if let error { failed.append("\(entry.n): \(error)") }
                next(index + 1)
            }
        }
        next(0)
    }

    /// Adds the selected card files to the POOL list their type allows (+SMP for WAV/AIFF, +INST for SFZ/.elmulti).
    @objc private func poolClicked() {
        let bankLetter = String(bank.titleOfSelectedItem?.last ?? "A")
        let lines = selectedEntries.compactMap { entry -> String? in
            guard let list = SidecarFiles.poolLists(for: entry.n).first else { return nil }
            return SidecarFiles.poolAddLine(list, bank: bankLetter, path: SidecarFiles.join(folder, entry.n))
        }
        guard !lines.isEmpty else { return say("Select WAV/AIFF samples or SFZ/.elmulti instruments on the card.") }
        var sent = 0
        func next(_ index: Int) {
            guard index < lines.count else {
                return say("Asked Sidecar to add \(sent) of \(lines.count) to POOL bank \(bankLetter). The result (SET, BANK FULL, IN POOL…) is in Sidecar's log.")
            }
            ops.poolAdd(lines[index]) { ok in sent += ok ? 1 : 0; next(index + 1) }
        }
        next(0)
    }

    // MARK: Helpers

    private func outcome(_ reply: Result<String, Error>, done: String) -> String {
        guard case .success(let text) = reply else { return "Sidecar did not answer." }
        let line = SidecarFiles.codeLine(text)
        return line.code == 200 ? done : "Not done: \(SidecarFiles.explain(line))"
    }

    private func ask(_ title: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// A scrolling list of paths for confirm and report dialogs (every path, not a sample).
    private func pathList(_ lines: [String]) -> NSView {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 160))
        text.string = lines.joined(separator: "\n")
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 160))
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        return scroll
    }

    private func say(_ text: String) { statusLine.stringValue = text }

    private func bytes(_ count: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file) }
}

extension SidecarFilesWindowController {
    /// Selects rows by name, for the offscreen render.
    func selectForRender(_ names: Set<String>) {
        table.selectRowIndexes(IndexSet(rows.indices.filter { names.contains(rows[$0].n) }), byExtendingSelection: false)
    }
}

/// `--render-sidecar-files <host> <png>`: draws the Files window from a (fake) Sidecar offscreen, two rows selected.
func sidecarFilesRender(host: String, to url: URL) {
    _ = NSApplication.shared
    let defaults = UserDefaults(suiteName: "sidecar-files-render")!
    defaults.set(host, forKey: SidecarDefaults.hostKey)
    let controller = SidecarFilesWindowController(link: SidecarLink(defaults: defaults))
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    controller.selectForRender(["A.wav", "B_Locked.wav"])
    guard let view = controller.window?.contentView else { return }
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
}

private var sidecarFilesController: SidecarFilesWindowController?

/// Shows the Sidecar Files window, creating it on first use.
func showSidecarFiles(link: SidecarLink) {
    let controller = sidecarFilesController ?? SidecarFilesWindowController(link: link)
    sidecarFilesController = controller
    controller.showWindow(nil)
    controller.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
}
