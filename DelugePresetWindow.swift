import Cocoa
import UniformTypeIdentifiers

// "Deluge Preset": the stock-firmware way to edit everything MIDI Follow can't reach (synth mode, oscillator / filter / LFO / FX
// types, unison, envelopes 1–4, patch cables shown). A preset is opened from the Deluge's card over USB (DelugeCard) or from
// a file on the Mac (the card in a reader), edited in place (DelugePreset) and saved as a NEW file next to the original —
// never over it. The Deluge plays the change once the saved preset is loaded on it: no stock command loads a preset remotely.

enum DelugePresetLayout {
    static let width: CGFloat = 640, margin: CGFloat = 20, columns = 8
    static let sectionsTop: CGFloat = 132, fieldsTop: CGFloat = 222, rowPitch: CGFloat = 104
    static let height = fieldsTop + rowPitch * 2 + 70
    static let folder = "/SYNTHS"
    static let sectionKey = "delugePresetSection"
    static let suffix = " DLG"
}

/// Where the open preset came from, and so where its copy is saved.
enum DelugePresetSource: Equatable {
    case card(path: String)
    case file(URL)
    var name: String {
        switch self {
        case .card(let path): (path as NSString).lastPathComponent
        case .file(let url): url.lastPathComponent
        }
    }
}

/// "NAME DLG.XML", or "NAME DLG 2.XML" … when taken: the copy never replaces a file.
func delugePresetCopyName(_ original: String, taken: Set<String>) -> String {
    var base = (original as NSString).deletingPathExtension
    if let range = base.range(of: #"\#(DelugePresetLayout.suffix)( \d+)?$"#, options: .regularExpression) { base.removeSubrange(range) }
    let lowerTaken = Set(taken.map { $0.lowercased() })
    for number in 1... {
        let name = base + DelugePresetLayout.suffix + (number == 1 ? "" : " \(number)") + ".XML"
        if !lowerTaken.contains(name.lowercased()) { return name }
    }
    return original
}

final class DelugePresetEditor: NSView {
    let card: DelugeCard
    private(set) var preset: DelugePreset?
    private(set) var source: DelugePresetSource?
    /// Names in the card's SYNTHS folder, from the last listing.
    private(set) var cardPresets: [String] = []

    private let title = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let listKey = NSButton(title: "LIST DELUGE PRESETS", target: nil, action: nil)
    private let presetMenu = NSPopUpButton()
    private let openKey = NSButton(title: "OPEN FILE…", target: nil, action: nil)
    private let saveKey = NSButton(title: "SAVE COPY", target: nil, action: nil)
    private var sectionKeys: [NSButton] = []
    private var knobs: [OctaRemoteKnob] = []
    private var menus: [NSPopUpButton] = []
    private var menuCaptions: [NSTextField] = []
    private var valueLabels: [NSTextField] = []
    private let cableText = NSTextField(wrappingLabelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    override var isFlipped: Bool { true }

    var section: DelugePresetSection {
        get { DelugePresetSection(rawValue: monitorDefaults.string(forKey: DelugePresetLayout.sectionKey) ?? "") ?? .sound }
        set { monitorDefaults.set(newValue.rawValue, forKey: DelugePresetLayout.sectionKey) }
    }
    private var fields: [DelugePresetField] { DelugePresetFields.all.filter { $0.section == section } }
    static let slots = DelugePresetSection.allCases.map { section in DelugePresetFields.all.filter { $0.section == section }.count }.max() ?? 0

    init(card: DelugeCard) {
        self.card = card
        super.init(frame: NSRect(x: 0, y: 0, width: DelugePresetLayout.width, height: DelugePresetLayout.height))
        title.attributedStringValue = NSAttributedString(string: "SYNTH PRESET", attributes: [
            .font: delugeFont(11, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent(0.7), .kern: 1.4])
        for label in [status, cableText, note] { label.font = delugeFont(10, weight: .regular); label.textColor = delugeCream.withAlphaComponent(0.65) }
        cableText.font = delugeFont(11, weight: .regular); cableText.textColor = delugeCream.withAlphaComponent(0.85)
        for (key, action, tip) in [
            (listKey, #selector(listClicked), "Lists \(DelugePresetLayout.folder) on the Deluge's SD card over USB (the card must be in the Deluge)"),
            (openKey, #selector(openClicked), "Opens a preset .XML from the Mac, e.g. the Deluge card in a card reader"),
            (saveKey, #selector(saveClicked), "Saves the edits as a new preset next to the original (\"… DLG.XML\"); the original is never replaced"),
        ] {
            applyDelugePad(key, fontSize: 9); key.target = self; key.action = action; key.toolTip = tip
        }
        presetMenu.target = self; presetMenu.action = #selector(presetChosen)
        presetMenu.toolTip = "Presets on the Deluge's card; choosing one reads it over USB"
        sectionKeys = DelugePresetSection.allCases.enumerated().map { index, section in
            let key = NSButton(title: section.rawValue, target: self, action: #selector(sectionClicked(_:)))
            applyDelugePad(key, fontSize: 9).lightColor = delugeRed
            key.tag = index
            return key
        }
        for index in 0..<Self.slots {
            let knob = OctaRemoteKnob()
            knob.accent = delugeLED; knob.captionFont = delugeFont(9, weight: .semibold)
            knob.onChange = { [weak self] in self?.turned(index, $0) }
            knobs.append(knob)
            let menu = NSPopUpButton(); menu.tag = index; menu.target = self; menu.action = #selector(menuChosen(_:))
            menu.font = delugeFont(10, weight: .semibold)
            menus.append(menu)
            let caption = NSTextField(labelWithString: ""); caption.font = delugeFont(9, weight: .semibold)
            caption.textColor = NSColor(white: 0.82, alpha: 1); caption.alignment = .center
            menuCaptions.append(caption)
            let label = NSTextField(labelWithString: ""); label.font = delugeFont(9, weight: .semibold); label.alignment = .center
            label.textColor = delugeCream.withAlphaComponent(0.85)
            valueLabels.append(label)
        }
        note.stringValue = "Saved presets play once loaded on the Deluge (SYNTH › SELECT › the \"DLG\" copy); the stock firmware has no "
            + "remote preset load. Sample, wavetable and DX7 oscillators keep their file but can't be chosen here."
        ([title, status, listKey, presetMenu, openKey, saveKey, cableText, note] + sectionKeys + knobs + menus + menuCaptions + valueLabels)
            .forEach(addSubview)
        showSection(); show("Open a preset: LIST DELUGE PRESETS (card in the Deluge) or OPEN FILE… (card in the Mac).")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: loading and saving

    @objc private func listClicked() {
        listKey.state = .off
        show("Listing \(DelugePresetLayout.folder) on the Deluge…")
        card.list(DelugePresetLayout.folder) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): show(error.message)
            case .success(let entries):
                cardPresets = entries.filter { !$0.isFolder && $0.name.uppercased().hasSuffix(".XML") }.map(\.name)
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                presetMenu.removeAllItems()
                presetMenu.addItems(withTitles: ["Choose a preset (\(cardPresets.count))"] + cardPresets)
                show("\(cardPresets.count) presets in \(DelugePresetLayout.folder). Choose one to open it.")
            }
        }
    }
    @objc private func presetChosen() {
        guard presetMenu.indexOfSelectedItem > 0 else { return }
        let path = DelugePresetLayout.folder + "/" + cardPresets[presetMenu.indexOfSelectedItem - 1]
        show("Reading \(path)…")
        card.read(path) { [weak self] result in
            switch result {
            case .failure(let error): self?.show(error.message)
            case .success(let bytes): self?.load(Data(bytes), from: .card(path: path))
            }
        }
    }
    @objc private func openClicked() {
        openKey.state = .off
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.xml]
        let mountedSynths = URL(fileURLWithPath: "/Volumes/DELUGE CARD/SYNTHS")
        if FileManager.default.fileExists(atPath: mountedSynths.path) { panel.directoryURL = mountedSynths }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else { return show("Couldn't read \(url.lastPathComponent).") }
        load(data, from: .file(url))
    }
    /// - Returns: false when the data isn't a synth preset.
    @discardableResult func load(_ data: Data, from source: DelugePresetSource) -> Bool {
        guard let preset = DelugePreset(data: data) else {
            show("\(source.name) is not a synth preset (no <sound> root: kits and songs aren't edited here)."); return false
        }
        self.preset = preset; self.source = source
        showSection()
        show("Editing \(source.name). Changes stay in DLG until SAVE COPY.")
        return true
    }
    @objc private func saveClicked() {
        saveKey.state = .off
        guard let preset, let source else { return show("Open a preset first.") }
        switch source {
        case .card(let path):
            let name = delugePresetCopyName(source.name, taken: Set(cardPresets))
            let target = (path as NSString).deletingLastPathComponent + "/" + name
            show("Saving \(target) on the Deluge…")
            card.write(target, bytes: Array(preset.data)) { [weak self] error in
                guard let self else { return }
                if let error { return show(error.message) }
                cardPresets.append(name)
                show("Saved \(target). On the Deluge: open the synth's preset list (SELECT) and load \(name).")
            }
        case .file(let url):
            let folder = url.deletingLastPathComponent()
            let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            let target = folder.appendingPathComponent(delugePresetCopyName(url.lastPathComponent, taken: taken))
            do {
                try preset.data.write(to: target, options: .withoutOverwriting)
                show("Saved \(target.lastPathComponent) next to the original. Put the card in the Deluge and load it there.")
            } catch { show("Couldn't save \(target.lastPathComponent): \(error.localizedDescription)") }
        }
    }

    // MARK: editing

    @objc private func sectionClicked(_ sender: NSButton) {
        sender.state = .off
        section = DelugePresetSection.allCases[sender.tag]
        showSection()
    }
    private func turned(_ index: Int, _ value: Int) {
        guard let preset, fields.indices.contains(index) else { return }
        preset.set(fields[index], number: value)
        showField(index)
    }
    @objc private func menuChosen(_ sender: NSPopUpButton) {
        guard let preset, fields.indices.contains(sender.tag), case .choice(let options) = fields[sender.tag].kind,
              options.indices.contains(sender.indexOfSelectedItem) else { return }
        preset.set(fields[sender.tag], text: options[sender.indexOfSelectedItem].value)
        showField(sender.tag)
    }

    // MARK: display

    private func show(_ message: String) {
        status.stringValue = [source.map { "Preset: \($0.name)" + (preset?.edited.isEmpty == false ? " · \(preset!.edited.count) edited" : "") },
                              message].compactMap { $0 }.joined(separator: "\n")
    }
    func showSection() {
        for key in sectionKeys { setOctaLit(key, key.tag == DelugePresetSection.allCases.firstIndex(of: section)) }
        let isCables = section == .cables
        cableText.isHidden = !isCables
        cableText.stringValue = (preset?.cables ?? []).map { "\($0.source)  →  \($0.destination)   \($0.amount > 0 ? "+" : "")\($0.amount)" }
            .joined(separator: "\n")
        if isCables, preset != nil, cableText.stringValue.isEmpty { cableText.stringValue = "No patch cables in this preset." }
        if isCables, preset != nil { cableText.stringValue += "\n\nPatch cables are shown, not edited, here: change them on the Deluge." }
        for index in 0..<Self.slots { showField(index) }
        saveKey.isEnabled = preset != nil
        needsLayout = true
    }
    private func showField(_ index: Int) {
        let knob = knobs[index], menu = menus[index], caption = menuCaptions[index], label = valueLabels[index]
        guard fields.indices.contains(index), section != .cables else {
            [knob, menu, caption, label].forEach { $0.isHidden = true }; return
        }
        let field = fields[index]
        let edited = preset?.edited.contains(field.id) == true
        label.textColor = edited ? delugeLED : delugeCream.withAlphaComponent(0.85)
        switch field.kind {
        case .choice(let options):
            knob.isHidden = true; menu.isHidden = false; caption.isHidden = false; label.isHidden = false
            caption.stringValue = field.caption
            let current = preset?.text(field)
            menu.removeAllItems()
            menu.addItems(withTitles: options.map(\.label))
            if let current, let index = options.firstIndex(where: { $0.value.caseInsensitiveCompare(current) == .orderedSame }) {
                menu.selectItem(at: index); label.stringValue = edited ? "EDITED" : ""
            } else {
                // A value this editor doesn't offer (a sample oscillator, an old numeric format): shown, kept unless changed.
                menu.addItem(withTitle: current.map { "\($0.uppercased()) (KEPT)" } ?? "—")
                menu.selectItem(at: options.count); label.stringValue = ""
            }
            menu.isEnabled = preset != nil
        case .param, .integer:
            menu.isHidden = true; caption.isHidden = true; knob.isHidden = false; label.isHidden = false
            knob.caption = field.caption
            if case .param(let scale) = field.kind { knob.range = scale.range }
            if case .integer(let range) = field.kind { knob.range = range }
            let value = preset?.number(field)
            knob.value = value; knob.pending = false
            label.stringValue = value.map(String.init) ?? (preset == nil ? "" : "NOT SET")
            knob.toolTip = "\(field.caption) · \(field.id) in the preset file, \(knob.range.lowerBound)…\(knob.range.upperBound) as on the Deluge."
        }
    }

    override func layout() {
        super.layout()
        let m = DelugePresetLayout.self, inner = bounds.width - m.margin * 2
        title.frame = NSRect(x: m.margin, y: 16, width: 200, height: 16)
        listKey.frame = NSRect(x: m.margin, y: 40, width: 150, height: 28)
        presetMenu.frame = NSRect(x: m.margin + 156, y: 41, width: inner - 156 - 196, height: 26)
        openKey.frame = NSRect(x: bounds.width - m.margin - 190, y: 40, width: 92, height: 28)
        saveKey.frame = NSRect(x: bounds.width - m.margin - 92, y: 40, width: 92, height: 28)
        status.frame = NSRect(x: m.margin, y: 76, width: inner, height: 50)
        let perRow = 5, gap: CGFloat = 6
        let keyWidth = ((inner - gap * CGFloat(perRow - 1)) / CGFloat(perRow)).rounded(.down)
        for (index, key) in sectionKeys.enumerated() {
            key.frame = NSRect(x: m.margin + CGFloat(index % perRow) * (keyWidth + gap), y: m.sectionsTop + CGFloat(index / perRow) * 38,
                               width: keyWidth, height: 32)
        }
        let size = DelugeFollowSection.knobSize, pitch = (inner - size.width) / CGFloat(m.columns - 1)
        for index in 0..<Self.slots {
            let x = m.margin + CGFloat(index % m.columns) * pitch, y = m.fieldsTop + CGFloat(index / m.columns) * m.rowPitch
            knobs[index].frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            menuCaptions[index].frame = NSRect(x: x - 12, y: y + 8, width: size.width + 24, height: 12)
            menus[index].frame = NSRect(x: x - 10, y: y + 26, width: size.width + 20, height: 24)
            valueLabels[index].frame = NSRect(x: x - 12, y: y + size.height + 4, width: size.width + 24, height: 12)
        }
        cableText.frame = NSRect(x: m.margin, y: m.fieldsTop, width: inner, height: m.rowPitch * 2)
        note.frame = NSRect(x: m.margin, y: bounds.height - 56, width: inner, height: 46)
    }
}

final class DelugePresetWindowController: NSWindowController {
    let editor: DelugePresetEditor

    init(editor: DelugePresetEditor) {
        self.editor = editor
        let size = NSSize(width: DelugePresetLayout.width, height: DelugePresetLayout.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Deluge Preset"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("DelugePresetWindow")
        let panel = OctaPanelView(frame: NSRect(origin: .zero, size: size))
        panel.baseColor = delugeCharcoal
        panel.addSubview(editor)
        editor.frame = panel.bounds
        window.contentView = panel
        super.init(window: window)
    }
    required init?(coder: NSCoder) { nil }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Copy naming, section layout and editing through the window; returns one PASS line.
func delugePresetWindowSelfTest() -> String {
    precondition(delugePresetCopyName("03 - INIT SAW.XML", taken: []) == "03 - INIT SAW DLG.XML", "copy name")
    precondition(delugePresetCopyName("03 - INIT SAW.XML", taken: ["03 - init saw dlg.xml"]) == "03 - INIT SAW DLG 2.XML", "never replaces")
    precondition(delugePresetCopyName("A DLG 2.XML", taken: ["A DLG.XML", "A DLG 2.XML"]) == "A DLG 3.XML", "copy of a copy")
    precondition(DelugePresetEditor.slots <= DelugePresetLayout.columns * 2, "every section fits two rows")
    let editor = DelugePresetEditor(card: DelugeCard { _ in false })
    let saved = editor.section
    defer { editor.section = saved }
    let xml = "<sound mode=\"fm\"><defaultParams lpfFrequency=\"0x00000000\"/><lpfMode>24dB</lpfMode></sound>"
    precondition(editor.load(Data(xml.utf8), from: .file(URL(fileURLWithPath: "/tmp/T.XML"))), "loads a synth preset")
    editor.section = .filter; editor.showSection(); editor.layoutSubtreeIfNeeded()
    let visibleKnobs = editor.subviews.compactMap { $0 as? OctaRemoteKnob }.filter { !$0.isHidden }
    let visibleMenus = editor.subviews.compactMap { $0 as? NSPopUpButton }.filter { !$0.isHidden && $0.tag >= 0 && $0.numberOfItems > 0 }
    precondition(visibleKnobs.count == 6 && visibleKnobs[0].value == 25 && visibleKnobs[0].range == 0...50, "LPF FREQ 0x0 = 25")
    precondition(visibleMenus.contains { $0.titleOfSelectedItem == "24DB" }, "LPF MODE menu shows the file's mode")
    precondition((visibleKnobs + visibleMenus).allSatisfy { editor.bounds.contains($0.frame) }, "controls inside the window")
    visibleKnobs[0].onChange?(40)
    precondition(editor.preset?.edited == ["defaultParams.lpfFrequency"], "a turn edits the preset")
    precondition(!editor.load(Data("<kit/>".utf8), from: .file(URL(fileURLWithPath: "/tmp/K.XML"))), "kits refused")
    return "PASS: Deluge preset window: sections fit, file values shown, edits tracked, copies never replace a file"
}
