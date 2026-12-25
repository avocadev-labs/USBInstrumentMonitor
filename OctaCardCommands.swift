import Cocoa

/// Status line for a batch: the one message, or a count and the last one.
func octaCardSummary(_ messages: [String]) -> String {
    messages.count == 1 ? messages[0] : "\(messages.count) done · last: \(messages.last ?? "")"
}

// Keyboard routing, menu validation, undo and the shortcut-only actions of the card window.
extension OctaCardWindowController: NSMenuItemValidation, NSWindowDelegate, NSSearchFieldDelegate {

    // MARK: Lists

    /// Right-click menu, list keys and list tooltips; the window matches ⌘ keys against the same menu.
    func installListKeys() {
        let menu = makeOctaCardMenu(target: self)
        folderTable.menu = menu; sampleTable.menu = menu
        folderTable.onKey = { [weak self] in self?.folderKey($0) ?? false }
        sampleTable.onKey = { [weak self] in self?.sampleKey($0) ?? false }
        folderTable.onSelectAll = { [weak self] in self?.selectAllSamples() }
        folderTable.toolTip = "↑↓ folders · ← parent · → or Return opens · Space plays · ⌘A selects every sample"
        sampleTable.toolTip = "↑↓ samples · ⇧↑↓ or ⇧-click extends · ← folders · Space plays · Esc clears the filter"
    }
    /// Plain keys only: arrows carry the function flag, so only ⌘⌥⌃⇧ count as modifiers.
    private func isPlain(_ event: NSEvent) -> Bool { event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty }
    private func folderKey(_ event: NSEvent) -> Bool {
        guard isPlain(event) else { return false }
        switch event.keyCode {
        case 49: playClicked()
        case 123: selectParentFolder()
        case 124, 36, 76: openFolder()
        default: return false
        }
        return true
    }
    private func sampleKey(_ event: NSEvent) -> Bool {
        guard isPlain(event) else { return false }
        switch event.keyCode {
        case 49: playClicked()
        case 123: window?.makeFirstResponder(folderTable)
        case 53 where !search.stringValue.isEmpty: clearFilter()
        default: return false
        }
        return true
    }
    /// Moves into the selected folder's samples, selecting the first when none is.
    private func openFolder() {
        window?.makeFirstResponder(sampleTable)
        if sampleTable.selectedRow < 0, !shown.isEmpty { sampleTable.selectRowIndexes([0], byExtendingSelection: false) }
        if sampleTable.selectedRow >= 0 { sampleTable.scrollRowToVisible(sampleTable.selectedRow) }
    }
    private func selectParentFolder() {
        guard let folder = selectedFolder, folder.contains("/"),
              let parent = folders.firstIndex(of: (folder as NSString).deletingLastPathComponent) else { return }
        folderTable.selectRowIndexes([parent], byExtendingSelection: false)
        folderTable.scrollRowToVisible(parent)
    }
    private func selectAllSamples() {
        window?.makeFirstResponder(sampleTable)
        sampleTable.selectAll(nil)
    }
    private func clearFilter() {
        search.stringValue = ""
        showFolder()
        window?.makeFirstResponder(sampleTable)
    }

    // MARK: Search field

    /// Esc clears the filter and returns to the list; ↓ or Return goes to the list keeping the filter.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === search else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): clearFilter()
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)): showFolder(); openFolder()
        default: return false
        }
        return true
    }

    // MARK: Validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        if action == #selector(focusSearch) { return true }
        if window?.firstResponder is NSText { return false }
        let edits: Set<Selector> = [#selector(addClicked), #selector(newFolderClicked), #selector(renameClicked),
                                    #selector(deleteClicked), #selector(paste(_:))]
        if edits.contains(action), !store.isCard { return false }
        switch action {
        case #selector(playClicked): return isPlaying || !selected.isEmpty
        case #selector(renameClicked), #selector(copy(_:)): return !selected.isEmpty
        case #selector(deleteClicked):
            return window?.firstResponder === folderTable ? selectedFolder?.hasPrefix("AUDIO/") == true : !selected.isEmpty
        case #selector(paste(_:)):
            return NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        default: return true
        }
    }
    /// Card changes undo on their own manager, so ⌘Z in the search field only undoes typing.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { window.firstResponder is NSText ? textUndo : fileUndo }

    // MARK: Shortcut actions

    @objc func focusSearch() { window?.makeFirstResponder(search) }
    @objc func copy(_ sender: Any?) {
        let urls = selected.map(store.url(of:))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
        statusLabel.stringValue = panelPixelText("Copied \(urls.count) sample(s) · ⌘V pastes into the selected AUDIO folder")
    }
    /// Card samples are copied into the selected folder; files from elsewhere are sent like ADD.
    @objc func paste(_ sender: Any?) {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .map(\.standardizedFileURL)
        let root = store.setRoot.standardizedFileURL.path + "/"
        let inside = urls.filter { $0.path.hasPrefix(root) }, outside = urls.filter { !$0.path.hasPrefix(root) }
        if !inside.isEmpty { duplicate(inside.map { String($0.path.dropFirst(root.count)) }, into: selectedFolder ?? "AUDIO") }
        if !outside.isEmpty { sendFiles(outside) }
    }
    @objc func infoClicked() {
        guard let window else { return }
        let alert = NSAlert()
        let path = selected.first.map { store.url(of: $0).path } ?? store.setRoot.appendingPathComponent(selectedFolder ?? "").path
        alert.messageText = selected.first?.name ?? selectedFolder ?? store.setRoot.lastPathComponent
        alert.informativeText = (inspectorLines().dropFirst(2) + ["", path]).joined(separator: "\n")
        alert.beginSheetModal(for: window)
    }
    /// Picks the card or any set folder; only the card's set is editable, anything else is browsed read-only.
    @objc func openSetClicked() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Open"
        panel.message = "Choose the card or a set folder. Only \(OctaCardPaths.currentSetName) on the mounted card can be edited."
        let cardMounted = FileManager.default.fileExists(atPath: OctaCardPaths.cardVolume.path)
        panel.directoryURL = cardMounted ? OctaCardPaths.cardVolume : OctaCardPaths.mirrorRoot
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openSet(url)
        }
    }
    private func openSet(_ url: URL) {
        let nested = url.appendingPathComponent(OctaCardPaths.currentSetName), fileManager = FileManager.default
        let root = (fileManager.fileExists(atPath: nested.path) ? nested : url).standardizedFileURL
        let card = OctaCardPaths.cardVolume.appendingPathComponent(OctaCardPaths.currentSetName).standardizedFileURL
        guard fileManager.fileExists(atPath: root.appendingPathComponent("AUDIO").path) else {
            statusLabel.stringValue = panelPixelText("No AUDIO folder in \(root.path)"); return
        }
        customSetRoot = root == card ? nil : root
        reload(resetStore: true)
    }
    /// The card set when mounted (else its mirror), or the ⌘O folder read-only.
    func makeStore() -> OctaCardStore {
        guard let root = customSetRoot else { return OctaCardStore() }
        let mirror = OctaCardStore(preferCard: false)
        return root == mirror.mirrorSet.standardizedFileURL ? mirror : OctaCardStore(setRoot: root, mirrorSet: root, isCard: false)
    }

    // MARK: Undoable changes

    private func registerUndo(_ name: String, _ inverse: @escaping (OctaCardWindowController) -> Void) {
        fileUndo.registerUndo(withTarget: self, handler: inverse)
        fileUndo.setActionName(name)
    }
    /// A sample known only by path, for undo steps that run before the rescan catches up; `move` reads path and name only.
    private func sample(at path: String) -> OctaCardSample {
        scan.samples.first { $0.path == path } ?? OctaCardSample(path: path, info: nil, bytes: 0, hasOT: false, usedBy: [])
    }
    /// Moves or renames samples (set-relative path → folder + name); ⌘Z moves them back and repoints the slots again.
    func relocate(_ moves: [(path: String, folder: String, name: String)], actionName: String) {
        var messages: [String] = [], inverse: [(path: String, folder: String, name: String)] = []
        for move in moves {
            let sample = sample(at: move.path), newPath = move.folder + "/" + move.name
            do {
                messages.append(try store.move(sample, to: move.folder, name: move.name))
                if newPath != move.path { inverse.append((newPath, sample.folder, sample.name)) }
            } catch { messages.append("\(sample.name): \(error.localizedDescription)") }
        }
        if !inverse.isEmpty { registerUndo(actionName) { $0.relocate(inverse, actionName: actionName) } }
        if !messages.isEmpty { finish(octaCardSummary(messages)) }
    }
    func createFolder(_ name: String, in parent: String) {
        do {
            let message = try store.makeFolder(named: name, in: parent), path = parent + "/" + name
            registerUndo("New Folder") { $0.removeFolder(path) }
            finish(message)
        } catch { finish(error.localizedDescription) }
    }
    private func removeFolder(_ path: String) {
        do {
            let message = try store.removeFolder(path)
            let name = (path as NSString).lastPathComponent, parent = (path as NSString).deletingLastPathComponent
            registerUndo("Delete Folder") { $0.createFolder(name, in: parent) }
            finish(message)
        } catch { finish(error.localizedDescription) }
    }
    /// ⌘Delete in the folder list: removes the selected AUDIO sub-folder after a confirmation; only an empty one goes.
    func deleteFolderConfirmed() {
        guard let window, let folder = selectedFolder, folder.hasPrefix("AUDIO/") else { return }
        let alert = NSAlert()
        alert.messageText = "Delete the folder \(folder) from the card?"
        alert.informativeText = "Only an empty folder is removed. ⌘Z brings it back."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.removeFolder(folder) }
        }
    }
    /// Copies card samples into `folder`; ⌘Z deletes the copies again (their Mac copies go to "_removed from card").
    private func duplicate(_ paths: [String], into folder: String) {
        var messages: [String] = [], copies: [String] = []
        for sample in paths.compactMap({ path in scan.samples.first { $0.path == path } }) {
            do {
                let copy = try store.copy(sample, to: folder)
                copies.append(copy); messages.append("\(sample.name) → \(copy)")
            } catch { messages.append("\(sample.name): \(error.localizedDescription)") }
        }
        if !copies.isEmpty { registerUndo("Paste") { $0.performEach(copies.map($0.sample(at:))) { try $0.delete($1) } } }
        finish(messages.isEmpty ? "Nothing to paste: copy samples from the list first." : octaCardSummary(messages))
    }
}
