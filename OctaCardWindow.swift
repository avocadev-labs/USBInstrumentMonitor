import AVFoundation
import Cocoa

/// "Octatrack Card": browse, audition and arrange the samples of the card's set. Edits need the card mounted (USB DISK MODE);
/// otherwise the Mac mirror is shown read-only. Moving or renaming repoints every project slot that loads the sample.
final class OctaCardWindowController: NSWindowController {
    private enum Metrics {
        static let width: CGFloat = 1060, height: CGFloat = 640, margin: CGFloat = 24, listTop: CGFloat = 92, keysTop: CGFloat = 560
    }
    private(set) var store = OctaCardStore()
    private(set) var scan = OctaCardScan()
    /// AUDIO and its sub-folders, then the project folders (project-local audio).
    private(set) var folders: [String] = []
    /// Samples of the selected folder, filtered by the search field.
    private(set) var shown: [OctaCardSample] = []
    let folderTable = makeOctaCardTable(columns: [("folder", "FOLDER", 200)])
    let sampleTable = makeOctaCardTable(columns: OctaCardColumn.allCases.map { ($0.rawValue, $0.rawValue, $0.width) })
    private let panel = OctaPanelView()
    private let sourceLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    private let inspector = NSTextField(wrappingLabelWithString: "")
    let search = NSSearchField()
    private var editKeys: [NSButton] = []
    private var player: AVAudioPlayer?
    private var mountObservers: [NSObjectProtocol] = []
    /// Result of the last edit, kept on the status line across the rescan it triggers.
    private var lastMessage: String?
    /// ⌘Z for card changes; the search field types into its own manager so ⌘Z there never touches files.
    let fileUndo = UndoManager(), textUndo = UndoManager()
    /// A folder picked with ⌘O, browsed read-only; nil = the card set (or its Mac mirror).
    var customSetRoot: URL?

    init() {
        let window = OctaCardKeyWindow(contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.height),
                                       styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Octatrack Card"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("OctaCardWindow")
        super.init(window: window)
        window.delegate = self
        buildViews()
        window.commandMenu = folderTable.menu
        let center = NSWorkspace.shared.notificationCenter
        mountObservers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map {
            center.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.customSetRoot = nil; self?.reload(resetStore: true) }
        }
        reload(resetStore: false)
    }
    required init?(coder: NSCoder) { nil }
    deinit { mountObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    // MARK: Building

    private func box(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        panelRect(x, top, width, height, panelHeight: Metrics.height)
    }
    private func scroller(_ table: NSTableView, _ frame: NSRect) -> NSScrollView {
        let scroll = NSScrollView(frame: frame)
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.borderType = .noBorder
        table.dataSource = self; table.delegate = self
        panel.addSubview(scroll)
        return scroll
    }
    @discardableResult private func key(_ title: String, _ action: Selector, x: CGFloat, tip: String, edits: Bool = true) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        let cell = OctaKeyCell(); cell.fontSize = 10
        applyOctaCell(button, cell); button.setButtonType(.momentaryPushIn)
        button.frame = box(x, Metrics.keysTop, 86, 44)
        button.toolTip = octaCardTooltip(tip, action)
        panel.addSubview(button)
        if edits { editKeys.append(button) }
        return button
    }
    private func buildViews() {
        let m = Metrics.self
        panel.frame = NSRect(x: 0, y: 0, width: m.width, height: m.height)
        window?.contentView = panel
        let title = NSTextField(labelWithString: "Octatrack Card")
        title.font = octaFont(25); title.frame = box(m.margin, 14, 300, 32); panel.addSubview(title)
        for (label, top) in [(sourceLabel, CGFloat(20)), (statusLabel, CGFloat(54))] {
            label.font = octaFont(10); label.textColor = .secondaryLabelColor; label.lineBreakMode = .byTruncatingTail
            label.frame = box(300, top, m.width - 300 - m.margin, 18); panel.addSubview(label)
        }
        search.placeholderString = "Filter"; search.frame = box(m.margin, 50, 200, 24)
        search.target = self; search.action = #selector(filterChanged); panel.addSubview(search)
        search.delegate = self; search.toolTip = "Filter (⌘F) · Esc clears and returns to the list · ↓ to the list"
        let listHeight = m.keysTop - 16 - m.listTop
        _ = scroller(folderTable, box(m.margin, m.listTop, 200, listHeight))
        _ = scroller(sampleTable, box(m.margin + 212, m.listTop, 580, listHeight))
        folderTable.registerForDraggedTypes([octaCardSampleType])
        sampleTable.registerForDraggedTypes([.fileURL])
        sampleTable.setDraggingSourceOperationMask(.move, forLocal: true)
        sampleTable.doubleAction = #selector(playClicked); sampleTable.target = self
        sampleTable.allowsMultipleSelection = true
        installListKeys()
        inspector.font = octaFont(10); inspector.textColor = NSColor(white: 0.93, alpha: 1)
        inspector.drawsBackground = true; inspector.backgroundColor = NSColor(white: 0.01, alpha: 1)
        inspector.frame = box(m.margin + 804, m.listTop, m.width - m.margin * 2 - 804, listHeight); panel.addSubview(inspector)
        key("PLAY", #selector(playClicked), x: m.margin, tip: "Play / Stop the selected sample", edits: false)
        key("ADD…", #selector(addClicked), x: m.margin + 92, tip: "Add audio files to the card")
        key("RENAME", #selector(renameClicked), x: m.margin + 184, tip: "Rename the selected sample")
        key("MOVE", #selector(moveClicked(_:)), x: m.margin + 276, tip: "Move the selected samples to a folder (or drag them onto one)")
        key("NEW DIR", #selector(newFolderClicked), x: m.margin + 368, tip: "New folder")
        key("DELETE", #selector(deleteClicked), x: m.margin + 460, tip: "Delete the selection")
        key("FINDER", #selector(revealClicked), x: m.margin + 552, tip: "Reveal in Finder", edits: false)
        key("RESCAN", #selector(rescanClicked), x: m.width - m.margin - 86, tip: "Rescan the card", edits: false)
        panel.dividers = [box(m.margin, 82, m.width - 2 * m.margin, 1), box(m.margin, m.keysTop - 10, m.width - 2 * m.margin, 1)]
    }

    // MARK: Data

    /// Rescans in the background; a mount change also re-picks card vs mirror.
    func reload(resetStore: Bool) {
        if resetStore {
            let previous = store
            store = makeStore()
            // Undo steps name card paths; they mean nothing on the mirror or another folder.
            if store.isCard != previous.isCard || store.setRoot != previous.setRoot { fileUndo.removeAllActions() }
        }
        let current = store
        statusLabel.stringValue = octaPixelText("Scanning…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = current.scan()
            DispatchQueue.main.async { self?.apply(result, from: current) }
        }
    }
    private func apply(_ result: OctaCardScan, from scanned: OctaCardStore) {
        guard scanned === store else { return }
        let selectedFolder = folderTable.selectedRow >= 0 && folderTable.selectedRow < folders.count ? folders[folderTable.selectedRow] : "AUDIO"
        scan = result
        folders = result.folders + result.projects
        folderTable.reloadData()
        folderTable.selectRowIndexes([folders.firstIndex(of: selectedFolder) ?? 0], byExtendingSelection: false)
        let wrong = result.samples.filter { OctaCompatibility.of($0.info) != .ready }.count
        sourceLabel.stringValue = octaPixelText(store.isCard
            ? "MICROCTA / \(OctaCardPaths.setName) · \(result.samples.count) samples · \(wrong) not 44.1k/16-24 bit · \(result.projects.count) projects · \(result.missing.count) missing slot samples"
            : customSetRoot.map { "\($0.path) · read-only · ⌘O to pick the card again" }
                ?? "CARD NOT MOUNTED · Mac mirror, read-only · USB DISK MODE on the Octatrack to edit")
        editKeys.forEach { $0.isEnabled = store.isCard }
        statusLabel.stringValue = octaPixelText(lastMessage ?? (store.isCard ? "Drop files on the list to send · drag samples onto a folder to move" : "Showing \(store.setRoot.path)"))
        showFolder()
    }
    /// Fills the sample list from the selected folder (its own files only) and the filter.
    func showFolder() {
        guard folderTable.selectedRow >= 0, folderTable.selectedRow < folders.count else { shown = []; sampleTable.reloadData(); return }
        let folder = folders[folderTable.selectedRow], filter = search.stringValue.lowercased()
        shown = scan.samples.filter { $0.folder == folder && (filter.isEmpty || $0.name.lowercased().contains(filter)) }
        sampleTable.reloadData()
        updateInspector()
    }
    var selected: [OctaCardSample] { sampleTable.selectedRowIndexes.compactMap { $0 < shown.count ? shown[$0] : nil } }
    /// The selected folder, or nil while none is.
    var selectedFolder: String? { folderTable.selectedRow >= 0 && folderTable.selectedRow < folders.count ? folders[folderTable.selectedRow] : nil }
    /// The LCD on the right: facts about the selected sample and the project slots that load it.
    func updateInspector() { inspector.stringValue = octaPixelText(inspectorLines().joined(separator: "\n")) }
    /// The inspector's lines, also shown by Show Info (⌘I).
    func inspectorLines() -> [String] {
        guard let sample = selected.first else {
            let folder = selectedFolder ?? ""
            var lines = [folder, "", "\(shown.count) samples", "\(shown.filter { !$0.usedBy.isEmpty }.count) used by projects"]
            let missing = scan.projects.contains(folder) ? scan.missing.filter { $0.hasPrefix(folder + " ") } : []
            if !missing.isEmpty { lines += ["", "MISSING (slot shows empty):"] + missing.map { String($0.dropFirst(folder.count + 1)) } }
            return lines
        }
        var lines = [sample.name, ""]
        if let info = sample.info {
            lines += ["\(info.bits)-bit · \(Double(info.sampleRate) / 1000)k · \(info.channels == 1 ? "mono" : "stereo")",
                      String(format: "%.3f s · %.1f MB", info.seconds, Double(sample.bytes) / 1_048_576)]
            if let bpm = octaNameBPM(sample.name) { lines.append(String(format: "%d BPM · %.2f bars", bpm, info.seconds * Double(bpm) / 240)) }
        }
        lines.append("Octatrack: \(OctaCompatibility.of(sample.info).label)" + (sample.hasOT ? " · .ot" : " · no .ot"))
        lines += ["", sample.usedBy.isEmpty ? "Not used by any project" : "Used by:"] + sample.usedBy
        if selected.count > 1 { lines += ["", "\(selected.count) selected"] }
        return lines
    }

    // MARK: Actions

    @objc private func filterChanged() { showFolder() }
    @objc func rescanClicked() { reload(resetStore: true) }
    var isPlaying: Bool { player?.isPlaying == true }
    @objc func playClicked() {
        if player?.isPlaying == true { player?.stop(); player = nil; return }
        guard let sample = selected.first else { return }
        player = try? AVAudioPlayer(contentsOf: store.url(of: sample))
        player?.play()
    }
    @objc func revealClicked() {
        let urls = selected.map(store.url(of:))
        if urls.isEmpty { NSWorkspace.shared.open(store.setRoot) } else { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
    @objc func addClicked() {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true; open.canChooseDirectories = false
        open.allowedContentTypes = [.audio]
        open.beginSheetModal(for: window!) { [weak self] response in if response == .OK { self?.sendFiles(open.urls) } }
    }
    @objc func renameClicked() {
        guard let sample = selected.first else { return }
        let field = NSTextField(string: sample.name); field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        let alert = NSAlert()
        alert.messageText = "Rename \(sample.name)"
        alert.informativeText = sample.usedBy.isEmpty ? "On the card and the Mac mirror." : "\(sample.usedBy.count) project slot(s) will be repointed to the new name."
        alert.accessoryView = field; alert.addButton(withTitle: "Rename"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window!) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.relocate([(sample.path, sample.folder, field.stringValue)], actionName: "Rename")
        }
        alert.window.makeFirstResponder(field)
    }
    @objc func moveClicked(_ sender: NSButton) {
        guard !selected.isEmpty else { return }
        let menu = NSMenu()
        for folder in scan.folders {
            let item = NSMenuItem(title: folder, action: #selector(moveMenuChosen(_:)), keyEquivalent: ""); item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }
    @objc private func moveMenuChosen(_ sender: NSMenuItem) { moveSamples(selected.map(\.path), to: sender.title) }
    @objc func newFolderClicked() {
        let parent = selectedFolder.flatMap { $0.hasPrefix("AUDIO") ? $0 : nil } ?? "AUDIO"
        let field = NSTextField(string: ""); field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        let alert = NSAlert()
        alert.messageText = "New folder in \(parent)"
        alert.accessoryView = field; alert.addButton(withTitle: "Create"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window!) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.createFolder(field.stringValue, in: parent)
        }
        alert.window.makeFirstResponder(field)
    }
    @objc func deleteClicked() {
        if window?.firstResponder === folderTable { return deleteFolderConfirmed() }
        let samples = selected
        guard !samples.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = samples.count == 1 ? "Delete \(samples[0].name) from the card?" : "Delete \(samples.count) samples from the card?"
        alert.informativeText = "Samples used by a project are skipped. The Mac copies move to \"_removed from card\". ⌘Z cannot undo a delete."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window!) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performEach(samples) { store, sample in try store.delete(sample) }
        }
    }
    /// Moves samples (set-relative paths) into a folder, keeping their names.
    func moveSamples(_ paths: [String], to folder: String) {
        let samples = paths.compactMap { path in scan.samples.first { $0.path == path } }.filter { $0.folder != folder }
        relocate(samples.map { ($0.path, folder, $0.name) }, actionName: "Move")
    }
    /// Sends Finder files through octa_send.py; runs off the main thread (conversion can take a while).
    func sendFiles(_ urls: [URL]) {
        let audio = urls.filter { OctaCardPaths.audioExtensions.contains($0.pathExtension.lowercased()) || $0.pathExtension.lowercased() == "flac" }
        guard !audio.isEmpty else { return }
        statusLabel.stringValue = octaPixelText("Sending \(audio.count) file(s)…")
        let current = store
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let message: String
            do { message = (try current.send(audio)).components(separatedBy: .newlines).last ?? "" } catch { message = error.localizedDescription }
            DispatchQueue.main.async { self?.finish(message) }
        }
    }
    func performEach(_ samples: [OctaCardSample], _ change: (OctaCardStore, OctaCardSample) throws -> String) {
        var messages: [String] = []
        for sample in samples {
            do { messages.append(try change(store, sample)) } catch { messages.append("\(sample.name): \(error.localizedDescription)") }
        }
        finish(octaCardSummary(messages))
    }
    func finish(_ message: String) {
        lastMessage = message
        reload(resetStore: false)
    }
}

private var octaCardController: OctaCardWindowController?

/// Shows the Octatrack Card window, creating it on first use.
func showOctaCard() {
    let controller = octaCardController ?? OctaCardWindowController()
    octaCardController = controller
    controller.showWindow(nil)
    controller.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
}
