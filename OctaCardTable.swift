import Cocoa

/// Pasteboard type for samples dragged from the list onto a folder.
let octaCardSampleType = NSPasteboard.PasteboardType("local.monitor.octa-card-sample")

/// Columns of the sample list.
enum OctaCardColumn: String, CaseIterable {
    case name = "NAME", length = "LENGTH", format = "FORMAT", fit = "OT", bpm = "BPM", used = "USED"
    var width: CGFloat { [CGFloat(234), 66, 92, 52, 44, 52][Self.allCases.firstIndex(of: self)!] }
    /// Cell text for a sample.
    func text(_ sample: OctaCardSample) -> String {
        switch self {
        case .name: return sample.name
        case .length: return sample.info.map { String(format: "%.2fs", $0.seconds) } ?? "—"
        case .format: return sample.info.map { "\($0.bits)/\(Double($0.sampleRate) / 1000)k \($0.channels == 1 ? "M" : "ST")" } ?? "?"
        case .fit: return OctaCompatibility.of(sample.info).label
        case .bpm: return octaNameBPM(sample.name).map(String.init) ?? ""
        case .used: return sample.usedBy.isEmpty ? "" : "\(sample.usedBy.count)"
        }
    }
}

/// A card list. Keys AppKit leaves alone (Space, ←/→, Return, Esc) go to `onKey` first; ↑/↓, ⇧-arrow and ⇧-click stay native
/// (they scroll the selection into view). `onSelectAll` lets ⌘A in the folder list select every sample.
final class OctaCardTableView: NSTableView {
    var onKey: ((NSEvent) -> Bool)?
    var onSelectAll: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    override func selectAll(_ sender: Any?) {
        if let onSelectAll { onSelectAll() } else { super.selectAll(sender) }
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(selectAll(_:)) && onSelectAll != nil ? true : super.validateUserInterfaceItem(item)
    }
    /// Right-click acts on the clicked row: it joins the selection first, as in Finder.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        window?.makeFirstResponder(self)
        return super.menu(for: event)
    }
}

/// Builds a plain, pixel-font table in the panel's colours.
func makeOctaCardTable(columns: [(id: String, title: String, width: CGFloat)]) -> OctaCardTableView {
    let table = OctaCardTableView()
    table.backgroundColor = NSColor(white: 0.06, alpha: 1)
    table.gridStyleMask = []; table.intercellSpacing = NSSize(width: 6, height: 2); table.rowHeight = 20
    table.usesAlternatingRowBackgroundColors = false; table.style = .plain; table.focusRingType = .none
    for column in columns {
        let tableColumn = NSTableColumn(identifier: .init(column.id))
        tableColumn.width = column.width
        tableColumn.headerCell.attributedStringValue = NSAttributedString(string: panelPixelText(column.title),
            attributes: [.font: panelFont(10), .foregroundColor: NSColor.secondaryLabelColor])
        table.addTableColumn(tableColumn)
    }
    if columns.count == 1 { table.headerView = nil }
    return table
}

/// A reusable pixel-font text cell.
func octaCardCell(_ table: NSTableView, _ text: String, colour: NSColor) -> NSTableCellView {
    let id = NSUserInterfaceItemIdentifier("octaCardCell")
    let cell = table.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
        let view = NSTableCellView(); view.identifier = id
        let field = NSTextField(labelWithString: ""); field.lineBreakMode = .byTruncatingMiddle
        field.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(field); view.textField = field
        NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
                                     field.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                                     field.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        return view
    }()
    cell.textField?.font = panelFont(10); cell.textField?.textColor = colour
    cell.textField?.stringValue = panelPixelText(text)
    return cell
}

extension OctaCardWindowController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === folderTable ? folders.count : shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === folderTable {
            let folder = folders[row], depth = folder.components(separatedBy: "/").count - 1
            return octaCardCell(tableView, String(repeating: "  ", count: depth) + (folder as NSString).lastPathComponent, colour: .labelColor)
        }
        let sample = shown[row], column = OctaCardColumn(rawValue: tableColumn?.identifier.rawValue ?? "") ?? .name
        var colour = NSColor.labelColor
        switch (column, OctaCompatibility.of(sample.info)) {
        case (.fit, .ready): colour = .systemGreen
        case (.fit, .wrongRate): colour = octaOrange
        case (.fit, .unsupported): colour = .systemRed
        case (.used, _): colour = octaOrange
        default: break
        }
        return octaCardCell(tableView, column.text(sample), colour: colour)
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === folderTable { showFolder() } else { updateInspector() }
    }

    // Samples drag out by path; Finder files drop onto the list (send to card), samples drop onto a folder (move).
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard tableView === sampleTable else { return nil }
        let item = NSPasteboardItem(); item.setString(shown[row].path, forType: octaCardSampleType)
        return item
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard store.isCard else { return [] }
        if tableView === folderTable, info.draggingPasteboard.types?.contains(octaCardSampleType) == true, row < folders.count {
            tableView.setDropRow(row, dropOperation: .on); return .move
        }
        if tableView === sampleTable, info.draggingPasteboard.types?.contains(.fileURL) == true {
            tableView.setDropRow(-1, dropOperation: .on); return .copy
        }
        return []
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        if tableView === folderTable {
            let paths = info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: octaCardSampleType) } ?? []
            moveSamples(paths, to: folders[row]); return true
        }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        sendFiles(urls); return !urls.isEmpty
    }
}
