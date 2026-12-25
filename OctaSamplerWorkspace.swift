import Cocoa

/// A key in the Octatrack look for the sampler page.
private func samplerKey(_ title: String, _ target: AnyObject, _ action: Selector, fontSize: CGFloat = 10, light: NSColor = octaOrange) -> NSButton {
    hardwareKey(title, family: .function, light: light, target: target, action: action, fontSize: fontSize, type: .momentaryPushIn)
}

private func samplerLabel(_ size: CGFloat = 10, color: NSColor = .secondaryLabelColor) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = panelFont(size); label.textColor = color; label.lineBreakMode = .byTruncatingTail
    return label
}

/// The Octatrack panel's SAMPLER page: sample browser with search, audition and waveform; slicing; the slice chain;
/// export to a local folder or the card. Owns its views; the panel only frames `view` and feeds machine state.
final class OctaSamplerWorkspace: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let height: CGFloat = 486
    let view = OctaFlippedView()
    /// From the panel: Octatrack MIDI port present and its USB audio device present.
    var machineStatus: () -> (midi: Bool, audio: Bool) = { (false, false) }
    /// Clock tempo, written to each exported .ot.
    var tempo: () -> Double = { 120 }

    private let midiLamp = samplerLamp("MIDI"), audioLamp = samplerLamp("USB AUDIO"), cardLamp = samplerLamp("CARD")
    private let rootPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let tableScroll = NSScrollView()
    private let countLabel = samplerLabel()
    private let fileLabel = samplerLabel(15, color: NSColor(white: 0.9, alpha: 1))
    private let infoLabel = samplerLabel()
    private let waveform = OctaWaveformView()
    private var modeKeys: [NSButton] = []
    private var valueDown: NSButton!, valueUp: NSButton!, addKey: NSButton!, auditionKey: NSButton!, octaKey: NSButton!
    private let valueLabel = samplerLabel(10, color: NSColor(white: 0.86, alpha: 1))
    private let hintLabel = samplerLabel()
    private let chainLabel = samplerLabel(15, color: NSColor(white: 0.86, alpha: 1))
    private var playChainKey: NSButton!, duplicateKey: NSButton!, removeKey: NSButton!, clearKey: NSButton!
    private let chainStrip = OctaChainStripView()
    private let chainScroll = NSScrollView()
    private let nameField = NSTextField(string: "")
    private var folderKey: NSButton!, exportKey: NSButton!, sendKey: NSButton!
    private let resultLabel = samplerLabel()

    private let cache = OctaSourceCache()
    private let auditioner = OctaAuditioner()
    private let defaults = monitorDefaults
    private var roots: [(title: String, url: URL)] = []
    private var allPaths: [String] = []
    private var shownPaths: [String] = []
    private var scanGeneration = 0
    private var source: OctaSamplerSource?
    private var mode = OctaSliceMode(rawValue: monitorDefaults.integer(forKey: "octaSamplerMode")) ?? .whole
    private var gridIndex = monitorDefaults.object(forKey: "octaSamplerGrid") as? Int ?? 4
    private var autoIndex = monitorDefaults.object(forKey: "octaSamplerAuto") as? Int ?? 2
    private var autoAudition = monitorDefaults.object(forKey: "octaSamplerAudition") as? Bool ?? true
    private var chain: [OctaChainBlock] = [] {
        didSet { saveChain(); chainStrip.blocks = chain; chainSelection = chainSelection.intersection(chain.map(\.id)); updateChainControls() }
    }
    private var chainSelection: Set<UUID> = [] { didSet { chainStrip.selected = chainSelection; updateChainControls() } }
    /// What the auditioner is playing, for the playhead and the lit chain block.
    private enum Playing { case slice(URL, start: Int, rate: Int), block(Int), chain(boundaries: [Int]) }
    private var playing: Playing?
    private var cardState = OctaCardState.notMounted
    private var timer: Timer?
    private var ticks = 0
    /// A first EXPORT (tag 0) or SEND (tag 1) press on a chain longer than 64 slices arms the split until this time.
    private var splitArmed: (tag: Int, until: Date)?
    private var busy = false { didSet { updateChainControls() } }
    /// FILE TO OCTA pressed while the card was away: sent as soon as MICROCTA mounts writable.
    private var pendingSend: (blocks: [OctaChainBlock], base: String)? { didSet { updateSliceControls() } }
    private var exportFolder: URL {
        get { defaults.url(forKey: "octaSamplerExportFolder") ?? OctaSamplerConfig.defaultExportFolder }
        set { defaults.set(newValue, forKey: "octaSamplerExportFolder") }
    }

    override init() {
        super.init()
        build()
        if let data = defaults.data(forKey: "octaSamplerChain"), let saved = try? JSONDecoder().decode([OctaChainBlock].self, from: data) { chain = saved }
        nameField.stringValue = defaults.string(forKey: "octaSamplerName") ?? "CHAIN"
        auditioner.onFinish = { [weak self] in self?.playbackEnded() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
        }
        reloadRoots()
        updateSliceControls(); updateChainControls()
    }

    // MARK: Building

    private func build() {
        for lamp in [midiLamp, audioLamp, cardLamp] { view.addSubview(lamp) }
        rootPopup.target = self; rootPopup.action = #selector(rootChosen)
        rootPopup.font = panelFont(10); rootPopup.controlSize = .small
        search.placeholderString = "Search"; search.font = .systemFont(ofSize: 11); search.controlSize = .small
        search.target = self; search.action = #selector(searchChanged); search.sendsSearchStringImmediately = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        table.addTableColumn(column); table.headerView = nil; table.rowHeight = 18
        table.backgroundColor = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.075, alpha: 1)
        table.dataSource = self; table.delegate = self; table.style = .plain
        table.target = self; table.doubleAction = #selector(addWholeFile)
        tableScroll.documentView = table; tableScroll.hasVerticalScroller = true; tableScroll.borderType = .noBorder
        tableScroll.drawsBackground = false
        [rootPopup, search, tableScroll, countLabel, fileLabel, infoLabel, waveform].forEach(view.addSubview)

        waveform.onSelect = { [weak self] _, clicked in self?.sliceClicked(clicked) }
        waveform.onAdd = { [weak self] selection in self?.addSlices(selection) }
        waveform.onEdit = { [weak self] status in self?.slicesEdited(status) }
        for sliceMode in OctaSliceMode.allCases {
            let key = samplerKey(sliceMode.title, self, #selector(modeClicked(_:)))
            key.tag = sliceMode.rawValue
            key.toolTip = ["Whole file as one slice", "Equal slices; − / + sets the count", "Transient detection; − / + sets the sensitivity",
                           "The slices in the file's own .ot (Octatrack slicing)"][sliceMode.rawValue]
            modeKeys.append(key); view.addSubview(key)
        }
        valueDown = samplerKey("-", self, #selector(valueStepped(_:)), fontSize: 15); valueDown.tag = -1
        valueUp = samplerKey("+", self, #selector(valueStepped(_:)), fontSize: 15); valueUp.tag = 1
        valueLabel.alignment = .center
        auditionKey = samplerKey("AUDITION", self, #selector(auditionToggled), light: octaReadyGreen)
        auditionKey.toolTip = "Play each file when it is selected in the browser"
        addKey = samplerKey("ADD TO CHAIN", self, #selector(addSelected))
        addKey.toolTip = "Append the selected slices (orange) to the chain. Double-click a slice adds it too."
        octaKey = samplerKey("FILE TO OCTA", self, #selector(sendFileToOcta))
        octaKey.toolTip = "Send this file with its slices (up to 64) to the card as one WAV + .ot. Without the card it waits and sends when MICROCTA mounts."
        hintLabel.stringValue = panelPixelText("HOVER 1-9 SLICES · OPT-CLICK CUTS · DRAG MARKERS")
        hintLabel.toolTip = "Hover + 1–9: that many equal slices from the mouse to the end. Option-click cuts (on a marker: removes it). "
            + "Drag a marker to move it. Wheel zooms, Shift-wheel scrolls. Click plays, Shift / ⌘ select, double-click adds to the chain."
        [valueDown, valueUp, valueLabel, auditionKey, addKey, octaKey, hintLabel].forEach { view.addSubview($0) }

        playChainKey = samplerKey("PLAY CHAIN", self, #selector(playChain), light: octaReadyGreen)
        duplicateKey = samplerKey("DUP", self, #selector(duplicateSelected)); duplicateKey.toolTip = "Duplicate the selected blocks (⌘D)"
        removeKey = samplerKey("REMOVE", self, #selector(removeSelected)); removeKey.toolTip = "Remove the selected blocks (Delete)"
        clearKey = samplerKey("CLEAR", self, #selector(clearChain)); clearKey.toolTip = "Remove every block (Option-click)"
        chainScroll.documentView = chainStrip; chainScroll.hasHorizontalScroller = true; chainScroll.hasVerticalScroller = false
        chainScroll.drawsBackground = true; chainScroll.backgroundColor = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.075, alpha: 1)
        chainScroll.borderType = .noBorder; chainScroll.horizontalScrollElasticity = .allowed
        chainStrip.onSelectionChange = { [weak self] selection in self?.chainSelection = selection }
        chainStrip.onAudition = { [weak self] index in self?.auditionBlock(index) }
        chainStrip.onRemove = { [weak self] index in self?.removeBlock(index) }
        chainStrip.onMove = { [weak self] ids, destination in self?.moveBlocks(ids, to: destination) }
        chainStrip.onDelete = { [weak self] in self?.removeSelected() }
        chainStrip.onDuplicate = { [weak self] in self?.duplicateSelected() }
        [chainLabel, playChainKey, duplicateKey, removeKey, clearKey, chainScroll].forEach { view.addSubview($0) }

        nameField.font = panelFont(15); nameField.placeholderString = "CHAIN"
        nameField.toolTip = "File name (ASCII, up to 32 characters; longer chains get _01, _02…)"
        nameField.target = self; nameField.action = #selector(nameEdited)
        folderKey = samplerKey("FOLDER", self, #selector(chooseExportFolder))
        exportKey = samplerKey("EXPORT", self, #selector(exportClicked(_:))); exportKey.tag = 0
        sendKey = samplerKey("SEND TO OCTA", self, #selector(exportClicked(_:))); sendKey.tag = 1
        resultLabel.usesSingleLineMode = false; resultLabel.cell?.wraps = true
        resultLabel.maximumNumberOfLines = 2; resultLabel.lineBreakMode = .byTruncatingTail
        [nameField, folderKey, exportKey, sendKey, resultLabel].forEach { view.addSubview($0) }
    }

    /// Places every control for a workspace `width` wide and `height` tall (top-down coordinates).
    func layout(width: CGFloat) {
        view.setFrameSize(NSSize(width: width, height: Self.height))
        midiLamp.frame = NSRect(x: 0, y: 0, width: 150, height: 18)
        audioLamp.frame = NSRect(x: 156, y: 0, width: 150, height: 18)
        cardLamp.frame = NSRect(x: 312, y: 0, width: width - 312, height: 18)
        let left: CGFloat = 230, right = left + 14, rightWidth = width - right
        rootPopup.frame = NSRect(x: -2, y: 24, width: left + 4, height: 24)
        search.frame = NSRect(x: 0, y: 52, width: left, height: 22)
        tableScroll.frame = NSRect(x: 0, y: 80, width: left, height: 196)
        table.tableColumns.first?.width = left - 16
        countLabel.frame = NSRect(x: 0, y: 280, width: left, height: 16)
        fileLabel.frame = NSRect(x: right, y: 24, width: rightWidth, height: 20)
        infoLabel.frame = NSRect(x: right, y: 44, width: rightWidth, height: 16)
        waveform.frame = NSRect(x: right, y: 62, width: rightWidth, height: 146)
        for (index, key) in modeKeys.enumerated() { key.frame = NSRect(x: right + CGFloat(index) * 54, y: 214, width: 50, height: 30) }
        let stepper = right + 4 * 54 + 4
        valueDown.frame = NSRect(x: stepper, y: 214, width: 30, height: 30)
        valueLabel.frame = NSRect(x: stepper + 30, y: 222, width: 38, height: 16)
        valueUp.frame = NSRect(x: stepper + 68, y: 214, width: 30, height: 30)
        addKey.frame = NSRect(x: width - 112, y: 214, width: 112, height: 30)
        auditionKey.frame = NSRect(x: width - 112, y: 250, width: 112, height: 28)
        octaKey.frame = NSRect(x: width - 222, y: 250, width: 104, height: 28)
        hintLabel.frame = NSRect(x: right, y: 256, width: rightWidth - 230, height: 16)
        chainLabel.frame = NSRect(x: 0, y: 306, width: 260, height: 20)
        clearKey.frame = NSRect(x: width - 64, y: 300, width: 64, height: 28)
        removeKey.frame = NSRect(x: width - 140, y: 300, width: 70, height: 28)
        duplicateKey.frame = NSRect(x: width - 196, y: 300, width: 50, height: 28)
        playChainKey.frame = NSRect(x: width - 306, y: 300, width: 104, height: 28)
        chainScroll.frame = NSRect(x: 0, y: 334, width: width, height: OctaChainStripView.blockSize.height + OctaChainStripView.inset * 2 + 12)
        chainStrip.resize()
        let exportTop: CGFloat = 448
        nameField.frame = NSRect(x: 0, y: exportTop + 2, width: 170, height: 26)
        folderKey.frame = NSRect(x: 176, y: exportTop, width: 64, height: 30)
        exportKey.frame = NSRect(x: 244, y: exportTop, width: 78, height: 30)
        sendKey.frame = NSRect(x: 326, y: exportTop, width: 116, height: 30)
        resultLabel.frame = NSRect(x: 450, y: exportTop, width: width - 450, height: 32)
    }

    /// The page became visible or hidden: polls status and the playhead only while shown; hiding stops audition.
    func setActive(_ active: Bool) {
        timer?.invalidate(); timer = nil
        guard active else { stopPlayback(); return }
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    // MARK: Status

    @objc private func volumesChanged() {
        reloadRoots(keepSelection: true); refreshStatus()
        if let pendingSend, cardState.canSend, !busy {
            self.pendingSend = nil
            write(pendingSend.blocks, base: pendingSend.base, toCard: true)
        }
    }

    /// MIDI and USB audio from the panel's detection; the card from the file system, never inferred from MIDI.
    func refreshStatus() {
        let machine = machineStatus()
        midiLamp.color = octaReadyGreen; midiLamp.lit = machine.midi
        midiLamp.title = machine.midi ? "MIDI CONNECTED" : "MIDI NOT FOUND"
        audioLamp.color = octaReadyGreen; audioLamp.lit = machine.audio
        audioLamp.title = machine.audio ? "USB AUDIO" : "NO USB AUDIO"
        cardState = OctaCardState(octaProbeCard())
        cardLamp.color = cardState == .ready ? octaReadyGreen : octaOrange
        cardLamp.lit = cardState != .notMounted
        cardLamp.title = cardState.label + (cardState == .ready ? " · \(OctaCardPaths.currentSetName)/\(OctaSamplerConfig.cardFolder)" : "")
        cardLamp.toolTip = cardState.help
        updateChainControls()
    }

    private func tick() {
        ticks += 1
        if ticks % 60 == 0 { refreshStatus() }
        let position = auditioner.position
        switch playing {
        case let .slice(url, start, rate)?:
            waveform.playhead = position.flatMap { url == source?.url ? start + Int($0 * Double(rate)) : nil }
        case let .chain(boundaries)?:
            let frame = Int((position ?? 0) * Double(OctaSamplerConfig.sampleRate))
            chainStrip.playingIndex = position == nil ? nil : boundaries.lastIndex { $0 <= frame }
        case let .block(index)?:
            chainStrip.playingIndex = position == nil ? nil : index
        case nil: break
        }
    }

    // MARK: Browser

    private func reloadRoots(keepSelection: Bool = false) {
        let store = OctaCardStore()
        roots = [("SAMPLE LIBRARY", OctaSamplerConfig.sampleLibrary),
                 (store.isCard ? "OCTA CARD AUDIO" : "OCTA CARD (MAC COPY)", store.setRoot.appendingPathComponent("AUDIO")),
                 ("EXPORTED CHAINS", exportFolder)]
        if let custom = defaults.url(forKey: "octaSamplerCustomRoot") { roots.append((custom.lastPathComponent.uppercased(), custom)) }
        let previous = keepSelection ? rootPopup.indexOfSelectedItem : defaults.integer(forKey: "octaSamplerRoot")
        rootPopup.removeAllItems()
        rootPopup.addItems(withTitles: roots.map(\.title) + ["CHOOSE FOLDER..."])
        rootPopup.selectItem(at: roots.indices.contains(previous) ? previous : 0)
        scanRoot()
    }
    @objc private func rootChosen() {
        guard rootPopup.indexOfSelectedItem < roots.count else { return chooseCustomRoot() }
        defaults.set(rootPopup.indexOfSelectedItem, forKey: "octaSamplerRoot")
        scanRoot()
    }
    private func chooseCustomRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Browse"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url, forKey: "octaSamplerCustomRoot")
            defaults.set(3, forKey: "octaSamplerRoot")
        }
        reloadRoots()
    }
    /// Lists the root's audio files off the main thread; a newer scan discards an older one.
    private func scanRoot() {
        let index = rootPopup.indexOfSelectedItem
        guard roots.indices.contains(index) else { return }
        let root = roots[index].url
        scanGeneration += 1
        let generation = scanGeneration
        allPaths = []; applySearch()
        countLabel.stringValue = panelPixelText("SCANNING...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let paths = octaScanAudio(root: root)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.scanGeneration else { return }
                self.allPaths = paths; self.applySearch()
            }
        }
    }
    private var currentRoot: URL? { roots.indices.contains(rootPopup.indexOfSelectedItem) ? roots[rootPopup.indexOfSelectedItem].url : nil }
    @objc private func searchChanged() { applySearch() }
    /// Every search word must appear in the file's path (case and diacritics ignored).
    private func applySearch() {
        let words = search.stringValue.lowercased().split(separator: " ").map(String.init)
        shownPaths = words.isEmpty ? allPaths : allPaths.filter { path in
            let haystack = path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return words.allSatisfy { haystack.contains($0) }
        }
        table.reloadData()
        countLabel.stringValue = panelPixelText("\(shownPaths.count) OF \(allPaths.count) FILES")
    }
    func numberOfRows(in tableView: NSTableView) -> Int { shownPaths.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField ?? {
            let field = NSTextField(labelWithString: ""); field.identifier = identifier
            field.font = panelFont(10); field.lineBreakMode = .byTruncatingMiddle; field.textColor = NSColor(white: 0.86, alpha: 1)
            return field
        }()
        let path = shownPaths[row]
        cell.stringValue = panelPixelText((path as NSString).lastPathComponent)
        cell.toolTip = path
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard table.selectedRow >= 0, let root = currentRoot else { return }
        loadSource(root.appendingPathComponent(shownPaths[table.selectedRow]))
    }

    // MARK: Source and slicing

    /// Decodes off the main thread; only the newest request is shown. The chain is not touched.
    private func loadSource(_ url: URL) {
        fileLabel.stringValue = panelPixelText(url.deletingPathExtension().lastPathComponent)
        infoLabel.stringValue = panelPixelText("LOADING...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self, cache] in
            let result = Result { try cache.source(url) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectedURL == url else { return }
                switch result {
                case let .success(loaded): self.show(loaded)
                case let .failure(error):
                    self.source = nil; self.waveform.setSource(mono: []); self.waveform.slices = []
                    self.waveform.placeholder = "CANNOT READ THIS FILE"
                    self.infoLabel.stringValue = panelPixelText(error.localizedDescription.uppercased())
                    self.updateSliceControls()
                }
            }
        }
    }
    private var selectedURL: URL? {
        guard table.selectedRow >= 0, table.selectedRow < shownPaths.count, let root = currentRoot else { return nil }
        return root.appendingPathComponent(shownPaths[table.selectedRow])
    }
    private func show(_ loaded: OctaSamplerSource) {
        source = loaded
        if mode == .ot, loaded.otSlices == nil { mode = .whole }
        waveform.setSource(mono: loaded.mono)
        let format = loaded.wav.format
        let compatibility = OctaCompatibility.of(OctaSampleInfo(channels: format.channels, sampleRate: format.sampleRate,
                                                                bits: format.encoding == .float ? 32 : format.bitsPerSample, frames: loaded.wav.frameCount))
        let converts = compatibility == .ready ? "" : " · EXPORT CONVERTS TO 44.1K"
        infoLabel.stringValue = panelPixelText(String(format: "%.2f S · %.1fK · %d-BIT · %@%@%@", loaded.wav.duration, Double(format.sampleRate) / 1000,
                                                     format.bitsPerSample, format.channels == 1 ? "MONO" : "STEREO", loaded.otSlices.map { " · .OT \($0.count) SLICES" } ?? "", converts))
        reslice()
        if autoAudition { auditionSource(range: nil) }
    }
    private func reslice() {
        guard let source else { waveform.slices = []; updateSliceControls(); return }
        let total = source.wav.frameCount
        switch mode {
        case .whole: waveform.slices = octaGridSlices(total: total, count: 1)
        case .grid: waveform.slices = octaGridSlices(total: total, count: OctaSamplerConfig.gridCounts[gridIndex])
        case .auto: waveform.slices = octaAutoSlices(mono: source.mono, sampleRate: source.wav.format.sampleRate,
                                                     sensitivity: OctaSamplerConfig.autoSensitivities[autoIndex])
        case .ot: waveform.slices = source.otSlices ?? octaGridSlices(total: total, count: 1)
        }
        waveform.selected = waveform.slices.count == 1 ? [0] : []
        updateSliceControls()
    }
    @objc private func modeClicked(_ sender: NSButton) {
        guard let picked = OctaSliceMode(rawValue: sender.tag), picked != .ot || source?.otSlices != nil else { return }
        mode = picked; defaults.set(mode.rawValue, forKey: "octaSamplerMode")
        reslice()
    }
    @objc private func valueStepped(_ sender: NSButton) {
        switch mode {
        case .grid: gridIndex = max(0, min(OctaSamplerConfig.gridCounts.count - 1, gridIndex + sender.tag)); defaults.set(gridIndex, forKey: "octaSamplerGrid")
        case .auto: autoIndex = max(0, min(OctaSamplerConfig.autoSensitivities.count - 1, autoIndex + sender.tag)); defaults.set(autoIndex, forKey: "octaSamplerAuto")
        default: return
        }
        reslice()
    }
    @objc private func auditionToggled() {
        autoAudition.toggle(); defaults.set(autoAudition, forKey: "octaSamplerAudition")
        if !autoAudition { stopPlayback() }
        updateSliceControls()
    }
    private func updateSliceControls() {
        for key in modeKeys { setOctaLit(key, key.tag == mode.rawValue); key.isEnabled = key.tag != OctaSliceMode.ot.rawValue || source?.otSlices != nil }
        let stepping = mode == .grid || mode == .auto
        valueDown.isEnabled = stepping; valueUp.isEnabled = stepping
        valueLabel.stringValue = mode == .grid ? "\(OctaSamplerConfig.gridCounts[gridIndex])"
            : mode == .auto ? "\(Int(OctaSamplerConfig.autoSensitivities[autoIndex] * 100))%" : ""
        setOctaLit(auditionKey, autoAudition)
        addKey.isEnabled = source != nil
        octaKey.isEnabled = source != nil || pendingSend != nil
        octaKey.title = pendingSend == nil ? "FILE TO OCTA" : "WAITING"
        setOctaLit(octaKey, pendingSend != nil)
        addKey.title = waveform.selected.count > 1 ? "ADD \(waveform.selected.count) SLICES" : "ADD TO CHAIN"
        releaseKeys()
    }
    /// Keys light only from the model (`setOctaLit`); a click must never leave a key latched on through its button state.
    private func releaseKeys() { views(in: view).forEach { if $0.state == .on, !($0 is NSPopUpButton) { $0.state = .off } } }
    private func views(in root: NSView) -> [NSButton] { root.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? views(in: $0) } }
    private func slicesEdited(_ status: String) {
        updateSliceControls()
        let count = waveform.slices.count
        report("\(status) · \(count) slice\(count == 1 ? "" : "s")" + (count > OctaSamplerConfig.maxSlices ? " (over 64: FILE TO OCTA refuses)" : ""))
    }
    /// FILE TO OCTA: the current file with its waveform slices as one WAV + .ot on the card, named after the file.
    /// Pressed again while waiting for the card, it cancels the wait.
    @objc private func sendFileToOcta() {
        if pendingSend != nil { pendingSend = nil; return report("FILE TO OCTA cancelled") }
        guard let source, !busy else { return }
        let slices = waveform.slices
        guard slices.count <= OctaSamplerConfig.maxSlices else {
            return report("\(slices.count) slices: FILE TO OCTA sends at most \(OctaSamplerConfig.maxSlices). Use fewer, or the chain's SEND (splits).")
        }
        let blocks = chainBlocks(from: source, slices: slices)
        let base = OctatrackExport.sanitize(source.url.deletingPathExtension().lastPathComponent)
        refreshStatus()
        guard cardState.canSend else {
            pendingSend = (blocks, base)
            return report("\(cardState.help) FILE TO OCTA waits: \(base) is sent as soon as the card mounts.")
        }
        write(blocks, base: base, toCard: true)
    }
    private func sliceClicked(_ index: Int) {
        updateSliceControls()
        guard waveform.slices.indices.contains(index) else { return }
        auditionSource(range: waveform.slices[index].start..<waveform.slices[index].end)
    }

    // MARK: Audition

    private func auditionSource(range: Range<Int>?) {
        guard let source else { return }
        let span = range ?? 0..<source.wav.frameCount
        auditioner.play(source.wav.slice(frames: span))
        playing = .slice(source.url, start: span.lowerBound, rate: source.wav.format.sampleRate)
        chainStrip.playingIndex = nil; updateChainControls()
    }
    private func auditionBlock(_ index: Int) {
        guard chain.indices.contains(index) else { return }
        let block = chain[index]
        do {
            let wav = try cache.source(block.source).wav
            guard block.end <= wav.frameCount else { throw OctaChainError.changedSource(block.name) }
            auditioner.play(wav.slice(frames: block.start..<block.end))
            playing = .block(index); chainStrip.playingIndex = index
            updateChainControls()
        } catch { report(error.localizedDescription) }
    }
    /// Renders the whole chain exactly as it will export (format, order, lengths) and plays it; pressing again stops.
    @objc private func playChain() {
        if case .chain? = playing, auditioner.isPlaying { return stopPlayback() }
        let blocks = chain
        guard !blocks.isEmpty else { return }
        report("Rendering chain…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self, cache] in
            let result = Result { try octaChainAudio(blocks, sources: cache.sources(for: blocks)) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch result {
                case let .success(audio):
                    self.auditioner.play(audio.wav)
                    self.playing = .chain(boundaries: octaChainSlices(lengths: audio.lengths).map(\.start))
                    self.waveform.playhead = nil
                    self.report("Playing \(blocks.count) slices · \(String(format: "%.2f", audio.wav.duration)) s")
                case let .failure(error): self.report(error.localizedDescription)
                }
                self.updateChainControls()
            }
        }
    }
    private func stopPlayback() { auditioner.stop(); playbackEnded() }
    private func playbackEnded() {
        playing = nil; waveform.playhead = nil; chainStrip.playingIndex = nil; updateChainControls()
    }

    // MARK: Chain

    @objc private func addSelected() { addSlices(waveform.selected.isEmpty ? Set(waveform.slices.indices) : waveform.selected) }
    /// Double-click in the browser: the file as one block, whatever the slice mode.
    @objc private func addWholeFile() {
        guard table.clickedRow >= 0, let source, source.url == selectedURL else { return }
        appendBlocks(from: source, slices: octaGridSlices(total: source.wav.frameCount, count: 1))
    }
    private func addSlices(_ selection: Set<Int>) {
        guard let source else { return }
        appendBlocks(from: source, slices: selection.sorted().compactMap { waveform.slices.indices.contains($0) ? waveform.slices[$0] : nil })
    }
    private func chainBlocks(from source: OctaSamplerSource, slices: [Slice]) -> [OctaChainBlock] {
        slices.map { slice in
            OctaChainBlock(source: source.url, slice: slice.id, start: slice.start, end: slice.end, sourceRate: source.wav.format.sampleRate,
                           peaks: octaPeaks(source.mono, range: slice.start..<slice.end, count: OctaSamplerConfig.blockPeakCount))
        }
    }
    private func appendBlocks(from source: OctaSamplerSource, slices: [Slice]) {
        let blocks = chainBlocks(from: source, slices: slices)
        guard !blocks.isEmpty else { return }
        chain += blocks
        chainSelection = Set(blocks.map(\.id))
        chainStrip.scrollToVisible(chainStrip.frameOf(chain.count - 1))
        report("Added \(blocks.count) slice\(blocks.count == 1 ? "" : "s") from \(source.name)")
    }
    private func moveBlocks(_ ids: Set<UUID>, to destination: Int) {
        stopIfChainPlaying()
        chain = octaChainMoving(chain, ids: ids, to: destination)
    }
    private func removeBlock(_ index: Int) {
        guard chain.indices.contains(index) else { return }
        stopIfChainPlaying()
        chain.remove(at: index)
    }
    @objc private func removeSelected() {
        guard !chainSelection.isEmpty else { return }
        stopIfChainPlaying()
        chain = octaChainRemoving(chain, ids: chainSelection)
    }
    @objc private func duplicateSelected() {
        guard !chainSelection.isEmpty else { return }
        stopIfChainPlaying()
        let result = octaChainDuplicating(chain, ids: chainSelection)
        chain = result.blocks; chainSelection = result.copies
    }
    /// Option-click clears at once; a plain click asks for a second press, so a full chain is not lost by accident.
    @objc private func clearChain() {
        guard !chain.isEmpty else { return }
        let confirmed = NSApp.currentEvent?.modifierFlags.contains(.option) == true || clearKey.title == "SURE?"
        guard confirmed else {
            clearKey.title = "SURE?"; releaseKeys()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.clearKey.title = "CLEAR" }
            return
        }
        clearKey.title = "CLEAR"
        stopIfChainPlaying(); chain = []
    }
    private func stopIfChainPlaying() {
        switch playing { case .chain?, .block?: stopPlayback(); default: break }
    }
    private func saveChain() { defaults.set(try? JSONEncoder().encode(chain), forKey: "octaSamplerChain") }

    private func updateChainControls() {
        let count = chain.count, parts = octaChainParts(count: count).count
        chainLabel.stringValue = panelPixelText("SLICE CHAIN \(String(format: "%02d", count))/\(OctaSamplerConfig.maxSlices)")
            + (parts > 1 ? panelPixelText(" · \(parts) PAIRS") : "")
        chainLabel.textColor = count > OctaSamplerConfig.maxSlices ? octaOrange : NSColor(white: 0.86, alpha: 1)
        let hasSelection = !chainSelection.isEmpty
        duplicateKey.isEnabled = hasSelection && !busy; removeKey.isEnabled = hasSelection && !busy
        clearKey.isEnabled = count > 0 && !busy; playChainKey.isEnabled = count > 0 && !busy
        var chainPlaying = false
        if case .chain? = playing { chainPlaying = auditioner.isPlaying }
        setOctaLit(playChainKey, chainPlaying)
        exportKey.isEnabled = count > 0 && !busy
        sendKey.isEnabled = count > 0 && !busy && cardState.canSend
        sendKey.toolTip = cardState.canSend ? cardState.help : "Unavailable: \(cardState.help)"
        exportKey.toolTip = "Save WAV + .ot to \(exportFolder.path)"
        let armedTag = splitArmed.flatMap { $0.until > Date() ? $0.tag : nil }
        exportKey.title = armedTag == 0 ? "SPLIT \(parts)" : "EXPORT"
        sendKey.title = armedTag == 1 ? "SEND \(parts) PAIRS" : "SEND TO OCTA"
        setOctaLit(exportKey, armedTag == 0); setOctaLit(sendKey, armedTag == 1)
        releaseKeys()
    }

    // MARK: Export

    @objc private func nameEdited() {
        let clean = OctatrackExport.sanitize(nameField.stringValue)
        nameField.stringValue = clean
        defaults.set(clean, forKey: "octaSamplerName")
    }
    @objc private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Export Here"; panel.directoryURL = exportFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { exportFolder = url; reloadRoots(keepSelection: true); report("Exports go to \(url.path)") }
        updateChainControls()
    }
    /// EXPORT (tag 0) writes locally, SEND (tag 1) to the card. Over 64 slices the first press offers the split, the second does it.
    @objc private func exportClicked(_ sender: NSButton) {
        nameEdited()
        let parts = octaChainParts(count: chain.count).count
        if parts > 1, !(splitArmed.map { $0.tag == sender.tag && $0.until > Date() } ?? false) {
            splitArmed = (sender.tag, Date().addingTimeInterval(OctaSamplerConfig.splitConfirmSeconds))
            report("\(chain.count) slices > \(OctaSamplerConfig.maxSlices): press again to split into \(parts) numbered WAV/.ot pairs")
            updateChainControls()
            DispatchQueue.main.asyncAfter(deadline: .now() + OctaSamplerConfig.splitConfirmSeconds + 0.1) { [weak self] in self?.updateChainControls() }
            return
        }
        splitArmed = nil
        if sender.tag == 1 { refreshStatus(); guard cardState.canSend else { return report(cardState.help) } }
        write(chain, base: nameField.stringValue, toCard: sender.tag == 1)
    }
    /// Renders `blocks` and writes them to the card (`toCard`) or the export folder, off the main thread; reports the result.
    private func write(_ blocks: [OctaChainBlock], base: String, toCard: Bool) {
        let bpm = tempo(), folder = exportFolder
        busy = true
        report(toCard ? "Sending to the card…" : "Exporting…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self, cache] in
            let result = Result { () -> [String] in
                if toCard { return try octaSendChain(blocks, cache: cache, base: base, bpm: bpm) }
                return try octaWriteChain(blocks, cache: cache, base: base, bpm: bpm, folder: folder).map { "\($0.wav.lastPathComponent) + .ot · \($0.summary)" }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.busy = false
                switch result {
                case let .success(lines):
                    let wanted = octaChainPartNames(base: base, parts: lines.count).first ?? base
                    let renamed = lines.first.map { !$0.hasPrefix(wanted + (toCard ? " " : ".")) } ?? false
                    self.report((renamed ? "\(wanted) exists, kept it; " : "") + (lines.count == 1 ? lines[0] : "\(lines.count) pairs · " + lines.joined(separator: " | ")))
                    if !toCard, self.currentRoot == folder { self.scanRoot() }
                case let .failure(error):
                    self.report((toCard ? "Send failed: " : "Export failed: ") + error.localizedDescription)
                }
                self.refreshStatus()
            }
        }
    }

    private func report(_ text: String) {
        resultLabel.stringValue = text; resultLabel.toolTip = text
    }
}

/// A sampler status lamp in the pixel font with a cream label; its LED colour is set on every update.
private func samplerLamp(_ title: String) -> StatusLamp {
    StatusLamp(title, color: octaReadyGreen, titleFont: panelFont(10), textColor: NSColor(srgbRed: 0.953, green: 0.922, blue: 0.867, alpha: 1))
}
