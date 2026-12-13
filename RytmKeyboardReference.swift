import Cocoa
import UniformTypeIdentifiers

/// ⌘K shortcut reference and ⌘, keyboard preferences, drawn inside the RYTM panel (a separate window would close the
/// transient popover). GUIDE = the cheat sheet (`RytmKeyGuideView`); SHORTCUTS = searchable actions with their keys,
/// context and MIDI class, rebinding with conflict checks, restore defaults, preset export / import, Locate rings the
/// control on the panel.
final class RytmKeyboardReferenceView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum Tab: Int { case guide, shortcuts, conflicts, settings }
    private unowned let controller: RytmKeyboardController
    private let header = NSTextField(labelWithString: "")
    private let tabs = NSSegmentedControl(labels: ["GUIDE", "SHORTCUTS", "CONFLICTS", "SETTINGS"], trackingMode: .selectOne, target: nil, action: nil)
    private let search = NSSearchField()
    private let guide = RytmKeyGuideView(), guideScroll = NSScrollView()
    private let table = NSTableView(), tableScroll = NSScrollView()
    private let conflictsText = NSTextView(), conflictsScroll = NSScrollView()
    private let settingsPane = NSView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private var buttons: [NSButton] = []
    private var rows: [RytmKeyAction] = []
    private let capture = NSButton(checkboxWithTitle: "Musical keyboard capture (⌘J)", target: nil, action: nil)
    private let capsFunc = NSButton(checkboxWithTitle: "Caps Lock latches FUNC", target: nil, action: nil)
    private let altHints = NSButton(checkboxWithTitle: "Hold ⌥ to show key hints on the panel", target: nil, action: nil)
    private let releaseToZero = NSButton(checkboxWithTitle: "PERF macros return to 0 on key release", target: nil, action: nil)
    private let padLayout = NSPopUpButton()
    private let longPress = NSTextField(), doubleTap = NSTextField()
    override var isFlipped: Bool { true }

    init(controller: RytmKeyboardController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.98).cgColor
        layer?.borderColor = NSColor(white: 0.3, alpha: 1).cgColor; layer?.borderWidth = 1; layer?.cornerRadius = 8
        header.font = panelFont(10); header.textColor = .secondaryLabelColor; header.lineBreakMode = .byTruncatingTail
        tabs.target = self; tabs.action = #selector(tabChanged); tabs.font = panelFont(10)
        search.placeholderString = "Search actions, keys or MIDI class (A–E)"; search.delegate = self
        let columns: [(String, String, CGFloat)] = [("action", "ACTION", 250), ("keys", "KEYS", 150), ("context", "CONTEXT", 120), ("midi", "MIDI", 54), ("how", "HOW IT REACHES THE RYTM", 600)]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); column.title = title; column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.rowHeight = 18; table.usesAlternatingRowBackgroundColors = true
        table.doubleAction = #selector(editKey); table.target = self
        tableScroll.documentView = table; tableScroll.hasVerticalScroller = true; tableScroll.hasHorizontalScroller = true
        guideScroll.documentView = guide; guideScroll.hasVerticalScroller = true; guideScroll.drawsBackground = false
        conflictsText.isEditable = false; conflictsText.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        conflictsText.backgroundColor = .clear; conflictsText.textColor = .labelColor
        conflictsScroll.documentView = conflictsText; conflictsScroll.hasVerticalScroller = true; conflictsScroll.drawsBackground = false
        conflictsText.autoresizingMask = [.width]
        note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor; note.maximumNumberOfLines = 2
        for (title, action) in [("Edit key…", #selector(editKey)), ("Remove key", #selector(removeKey)), ("Locate", #selector(locate)),
                                ("Restore defaults", #selector(restoreDefaults)), ("Export…", #selector(exportPreset)),
                                ("Import…", #selector(importPreset)), ("Close (Esc)", #selector(close))] {
            let button = NSButton(title: title, target: self, action: action); button.bezelStyle = .rounded; button.font = .systemFont(ofSize: 11)
            buttons.append(button)
        }
        buildSettings()
        [header, tabs, search, guideScroll, tableScroll, conflictsScroll, settingsPane, note].forEach(addSubview)
        buttons.forEach(addSubview)
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { nil }

    private func buildSettings() {
        for box in [capture, capsFunc, altHints, releaseToZero] { box.target = self; box.action = #selector(settingToggled(_:)); settingsPane.addSubview(box) }
        RytmPadKeyLayout.allCases.forEach { padLayout.addItem(withTitle: $0.title) }
        padLayout.target = self; padLayout.action = #selector(padLayoutChosen)
        settingsPane.addSubview(padLayout)
        for (field, label) in [(longPress, "Long press (ms)"), (doubleTap, "Double tap (ms)")] {
            let title = NSTextField(labelWithString: label); title.font = .systemFont(ofSize: 11); title.tag = field === longPress ? 1 : 2
            field.target = self; field.action = #selector(timingChanged)
            settingsPane.addSubview(title); settingsPane.addSubview(field)
        }
        var y: CGFloat = 4
        for box in [capture, capsFunc, altHints, releaseToZero] { box.frame = NSRect(x: 0, y: y, width: 420, height: 20); y += 26 }
        padLayout.frame = NSRect(x: 0, y: y + 4, width: 300, height: 26); y += 40
        for (index, field) in [longPress, doubleTap].enumerated() {
            settingsPane.subviews.first { ($0 as? NSTextField)?.tag == index + 1 }?.frame = NSRect(x: 0, y: y + 3, width: 120, height: 18)
            field.frame = NSRect(x: 124, y: y, width: 70, height: 22); y += 30
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width, inset: CGFloat = 14
        header.frame = NSRect(x: inset, y: 10, width: width - 2 * inset, height: 16)
        tabs.frame = NSRect(x: inset, y: 32, width: 400, height: 24)
        search.frame = NSRect(x: inset + 410, y: 32, width: width - 2 * inset - 410, height: 24)
        let bottom = bounds.height - 70
        let content = NSRect(x: inset, y: 64, width: width - 2 * inset, height: bottom - 64)
        tableScroll.frame = content; conflictsScroll.frame = content; settingsPane.frame = content
        guideScroll.frame = content; guide.fit(width: content.width - 18)
        conflictsText.frame = NSRect(origin: .zero, size: content.size)
        note.frame = NSRect(x: inset, y: bottom + 4, width: width - 2 * inset, height: 30)
        var x = inset
        for button in buttons {
            let size = button.fittingSize
            button.frame = NSRect(x: x, y: bounds.height - 32, width: size.width + 8, height: 24); x += size.width + 14
        }
    }

    func show(tab: Tab) {
        tabs.selectedSegment = tab.rawValue
        refresh()
        window?.makeFirstResponder(tab == .shortcuts || tab == .guide ? search : nil)
    }

    private func refresh() {
        let tab = Tab(rawValue: tabs.selectedSegment) ?? .guide
        header.stringValue = panelPixelText("RYTM KEYBOARD · NOW: \(controller.contextDescription)")
        tableScroll.isHidden = tab != .shortcuts; search.isHidden = tab != .shortcuts && tab != .guide
        guideScroll.isHidden = tab != .guide
        conflictsScroll.isHidden = tab != .conflicts; settingsPane.isHidden = tab != .settings
        buttons.forEach { button in
            button.isHidden = tab == .guide ? button.title != "Close (Esc)"
                : tab != .shortcuts && !["Restore defaults", "Export…", "Import…", "Close (Esc)"].contains(button.title)
        }
        let query = search.stringValue.lowercased()
        guide.reload(bindings: controller.settings.preset.bindings, query: query, width: max(guideScroll.frame.width - 18, 0))
        rows = RytmKeyAction.all.filter { action in
            guard !query.isEmpty else { return true }
            let capability = RytmCapabilityRegistry.capability(action)
            return [action.title, action.section, keys(action), capability.kind.rawValue, capability.evidence].joined(separator: " ").lowercased().contains(query)
        }
        table.reloadData()
        let conflicts = RytmShortcutConflictDetector.conflicts(controller.settings.preset.bindings)
        let open = conflicts.filter { !$0.resolved }
        conflictsText.string = (open.isEmpty ? "No unresolved conflicts.\n\n" : "UNRESOLVED (\(open.count)):\n" + open.map { "• [\($0.kind.rawValue)] \($0.message)" }.joined(separator: "\n") + "\n\n")
            + "RESOLVED BY DESIGN:\n" + conflicts.filter(\.resolved).map { "• [\($0.kind.rawValue)] \($0.message)" }.joined(separator: "\n")
        let preset = controller.settings.preset
        capture.state = controller.settings.capture ? .on : .off
        capsFunc.state = preset.capsLockFunc ? .on : .off
        altHints.state = preset.altHints ? .on : .off
        releaseToZero.state = preset.perfReleaseToZero ? .on : .off
        padLayout.selectItem(at: RytmPadKeyLayout.allCases.firstIndex(of: preset.padLayout) ?? 0)
        longPress.stringValue = String(Int(preset.timing.longPress * 1000)); doubleTap.stringValue = String(Int(preset.timing.doubleTap * 1000))
        if note.stringValue.isEmpty || controller.recording == nil {
            note.stringValue = tab == .guide ? "The keys as bound now, in the \(preset.padLayout.title) layout. Change them in SHORTCUTS; dimmed = no path to the Rytm's hardware."
                : open.isEmpty ? "Double-click a row to change its key. MIDI: A documented MIDI · B SysEx · C app · D local editor only · E not on hardware (dimmed)."
                : "\(open.count) unresolved conflict\(open.count == 1 ? "" : "s"): see CONFLICTS."
        }
    }

    private func keys(_ action: RytmKeyAction) -> String {
        controller.settings.preset.bindings.filter { $0.actionID == action.id }.map(\.title).joined(separator: ", ")
    }
    private var selected: RytmKeyAction? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let action = rows[row], capability = RytmCapabilityRegistry.capability(action)
        let bindings = controller.settings.preset.bindings.filter { $0.actionID == action.id }
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "action": text = "\(action.section) · \(action.title)"
        case "keys": text = bindings.isEmpty ? "—" : bindings.map(\.title).joined(separator: ", ")
        case "context": text = Set(bindings.map(\.layer.title)).sorted().joined(separator: ", ")
        case "midi": text = capability.kind.rawValue + (capability.hardwareTested ? " ✓hw" : "")
        default: text = capability.evidence
        }
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11); field.lineBreakMode = .byTruncatingTail; field.toolTip = capability.evidence
        field.textColor = capability.kind == .unsupported ? .tertiaryLabelColor : .labelColor
        return field
    }
    func controlTextDidChange(_ notification: Notification) { refresh() }

    // MARK: Buttons

    @objc private func tabChanged() { refresh() }
    @objc private func editKey() {
        guard let action = selected else { note.stringValue = "Select an action first."; return }
        note.stringValue = "Press the new key for “\(action.title)” (with its modifiers). Esc cancels."
        window?.makeFirstResponder(nil)
        controller.recording = { [weak self] input in self?.recorded(input, for: action) }
    }
    private func recorded(_ input: RytmKeyInput, for action: RytmKeyAction) {
        controller.recording = nil
        guard input.keyCode != 53 else { note.stringValue = "Unchanged."; return }
        let settings = controller.settings
        let existing = settings.preset.bindings.firstIndex { $0.actionID == action.id && $0.gesture == .press }
        var binding = existing.map { settings.preset.bindings[$0] } ?? RytmKeyBinding(action, .global, input.keyCode)
        binding.stroke = RytmKeyStroke(keyCode: input.keyCode, mods: input.mods)
        if binding.layer == .function { binding.stroke.mods.remove(.shift) }
        var trial = settings.preset.bindings
        if let existing { trial[existing] = binding } else { trial.append(binding) }
        let fresh = RytmShortcutConflictDetector.conflicts(trial).filter { conflict in !conflict.resolved && conflict.bindings.contains(binding) }
        if let problem = fresh.first {
            note.stringValue = "Not changed: \(problem.message)"
            return
        }
        settings.update { $0.bindings = trial }
        controller.bindingsChanged()
        note.stringValue = "“\(action.title)” = \(binding.title)."
        refresh()
    }
    @objc private func removeKey() {
        guard let action = selected else { return }
        controller.settings.update { $0.bindings.removeAll { $0.actionID == action.id } }
        controller.bindingsChanged()
        note.stringValue = "“\(action.title)” has no key now (still clickable on the panel)."
        refresh()
    }
    @objc private func locate() {
        guard let action = selected else { return }
        _ = controller.dismissReference()
        if !controller.locate(action) { controller.owner.say("\(action.title) has no control on the panel in this view.") }
    }
    @objc private func restoreDefaults() {
        controller.settings.restoreDefaults(); controller.bindingsChanged()
        note.stringValue = "Default keys restored."; refresh()
    }
    @objc private func exportPreset() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Rytm Keyboard.json"; panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try controller.settings.export().write(to: url); note.stringValue = "Exported to \(url.lastPathComponent)." }
        catch { note.stringValue = "Export failed: \(error.localizedDescription)" }
    }
    @objc private func importPreset() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try controller.settings.importPreset(try Data(contentsOf: url))
            controller.bindingsChanged(); note.stringValue = "Imported \(url.lastPathComponent)."
        } catch { note.stringValue = "Not imported (the file was left unchanged): \(error)" }
        refresh()
    }
    @objc private func close() { _ = controller.dismissReference() }

    // MARK: Settings

    @objc private func settingToggled(_ sender: NSButton) {
        let on = sender.state == .on
        switch sender {
        case capture: controller.settings.capture = on; controller.showState()
        case capsFunc: controller.settings.update { $0.capsLockFunc = on }
        case altHints: controller.settings.update { $0.altHints = on }
        default: controller.settings.update { $0.perfReleaseToZero = on }
        }
        refresh()
    }
    @objc private func padLayoutChosen() {
        controller.settings.setPadLayout(RytmPadKeyLayout.allCases[padLayout.indexOfSelectedItem])
        controller.bindingsChanged(); refresh()
    }
    @objc private func timingChanged() {
        let long = min(max(Double(longPress.stringValue) ?? 450, 150), 2000), double = min(max(Double(doubleTap.stringValue) ?? 250, 100), 1000)
        controller.settings.update { $0.timing.longPress = long / 1000; $0.timing.doubleTap = double / 1000 }
        controller.bindingsChanged(); refresh()
    }
}
