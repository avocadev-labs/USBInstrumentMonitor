import Cocoa
import AVFoundation

/// SOUND view geometry (flipped, top-left origin), in points. The waveform exists only on the SMPL page; every other
/// page uses the whole content area below the page keys.
enum RytmSamplerMetrics {
    static let width = OctaMetrics.width, margin = OctaMetrics.margin
    static let tracksTop: CGFloat = 0, infoTop: CGFloat = 40, pagesTop: CGFloat = 60, contentTop: CGFloat = 98, contentHeight: CGFloat = 320
    /// SMPL page: waveform, its tool row, then the eight SMPL knobs.
    static let waveTop = contentTop, waveHeight: CGFloat = 140, toolsTop = contentTop + 146, sampleKnobsTop = contentTop + 180
    /// Other knob pages: a header row (machine menu / TRIG or FX block keys), the knobs, then the page facts.
    static let knobsTop = contentTop + 36, knobHeight: CGFloat = 104, referenceHeight: CGFloat = 26
    static let statusTop = contentTop + contentHeight + 4
    static let height = statusTop + 30
}

/// SOUND pages. The first six are the Rytm's own track pages in its key order (TRIG, SRC, SMPL, FLTR, AMP, LFO): TRIG is
/// pattern / sequencer data, the other five the track's sound. SAMPLING (global sampler), LIBRARY (project slots and +Drive)
/// and FX (the kit's FX track) are not track pages and sit in their own group. SECTIONS (RytmSectionViews.swift) stacks the
/// pages' knobs in ten collapsible sections; it leads the row but was added last, so stored page numbers keep their meaning.
enum RytmSamplerPage: Int, CaseIterable {
    case trig, src, sample, filter, amp, lfo, sampling, library, fx, sections
    var title: String { ["TRIG", "SRC", "SMPL", "FLTR", "AMP", "LFO", "SAMPLING", "LIBRARY", "FX", "SECTIONS"][rawValue] }
    static let editing: [RytmSamplerPage] = [.sections, .trig, .src, .sample, .filter, .amp, .lfo]
    static let tools: [RytmSamplerPage] = [.sampling, .library, .fx]
    /// Pages that are eight knobs of one track (or of the FX track).
    var isKnobPage: Bool { ![.sampling, .library, .sections].contains(self) }
    /// The open page, from `rytmSoundTab`; before TRIG existed it was `rytmSmplTab`, numbered one lower.
    static var stored: RytmSamplerPage {
        let defaults = monitorDefaults
        if let raw = defaults.object(forKey: "rytmSoundTab") as? Int { return RytmSamplerPage(rawValue: raw) ?? .sample }
        return (defaults.object(forKey: "rytmSmplTab") as? Int).flatMap { RytmSamplerPage(rawValue: $0 + 1) } ?? .sample
    }
}

/// Where SAMPLER prepares files for Elektron Transfer (it never sends samples to the Rytm itself).
let rytmTransferStaging = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Music/Music Production/Hardware/Analog Rytm Backup/Rytm Samples To Transfer")

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// A momentary panel key in the Rytm's lettering (SOUND workspace, SECTIONS).
/// - Parameters: title: key text; target / action: click handler; tag: the button's tag; size: font size.
/// - Returns: the configured button, not yet placed.
func rytmPanelKey(_ title: String, target: AnyObject, action: Selector, tag: Int = 0, size: CGFloat = 10) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    button.tag = tag
    let cell = OctaKeyCell(); cell.fontSize = size; cell.lightColor = rytmWhite
    applyOctaCell(button, cell); button.setButtonType(.momentaryPushIn)
    return button
}

/// The RYTM › SAMPLER view: a remote for one track's sound at a time. Values come from the kit work buffer and the
/// Rytm's own knob output; edits go out as CC / NRPN on the track's channel. Sample names and audio are read from the
/// +Drive over the Elektron transfer protocol (`RytmDriveLink`); it never sends a kit, sound or sample to the Rytm.
final class RytmSamplerWorkspace: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view: NSView = FlippedView()
    let link: RytmSamplerLink
    let drive = RytmDriveLink()
    /// Opens another RYTM view (SAMPLING page → RECORDER).
    var showView: ((RytmView) -> Void)?
    /// SECTIONS › PERFORMANCE asked for a PADS mode (its focused view).
    var showPadMode: ((RytmPadMode) -> Void)?
    /// A track key was clicked here; the PADS view moves its red PLAY pad to match.
    var trackChanged: ((Int) -> Void)?
    private var track = monitorDefaults.integer(forKey: "rytmSamplerTrack") {
        didSet { monitorDefaults.set(track, forKey: "rytmSamplerTrack") }
    }
    private var page = RytmSamplerPage.stored {
        didSet { monitorDefaults.set(page.rawValue, forKey: "rytmSoundTab"); link.wantsPattern = page == .trig }
    }
    /// FX block (index into `rytmFXPages`), TRIG block (index into `rytmTrigPages`) and LIBRARY sub-page (false = project
    /// slots, true = +Drive browser).
    private var fxPage = monitorDefaults.integer(forKey: "rytmSmplFXBlock") {
        didSet { monitorDefaults.set(fxPage, forKey: "rytmSmplFXBlock") }
    }
    private var trigPage = monitorDefaults.integer(forKey: "rytmSoundTrigBlock") {
        didSet { monitorDefaults.set(trigPage, forKey: "rytmSoundTrigBlock") }
    }
    private var libraryShowsDrive = monitorDefaults.bool(forKey: "rytmSmplLibraryDrive") {
        didSet { monitorDefaults.set(libraryShowsDrive, forKey: "rytmSmplLibraryDrive") }
    }
    /// The track the knobs edit: the selected drum track, or the FX track on the FX tab.
    private var editTrack: Int { page == .fx ? rytmFXTrack : track }
    /// Local files linked to Rytm samples, by the sample's 16-byte identity (hex) → path.
    private var linkedFiles = monitorDefaults.dictionary(forKey: "rytmSamplerLinkedFiles") as? [String: String] ?? [:] {
        didSet { monitorDefaults.set(linkedFiles, forKey: "rytmSamplerLinkedFiles") }
    }
    /// What the waveform shows: the selected track's sample, a LIBRARY slot or a +DRIVE file.
    private enum Shown: Equatable { case track, slot(Int), file(RytmDriveEntry) }
    private var shown = Shown.track
    private var trackKeys: [NSButton] = [], pageKeys: [NSButton] = [], fxKeys: [NSButton] = [], trigKeys: [NSButton] = [], libraryKeys: [NSButton] = []
    private var sampleTools: [NSView] = []
    private var references: [NSTextField] = []
    private let pageNote = NSTextField(wrappingLabelWithString: "")
    private let info = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let waveform = RytmWaveformView(frame: .zero)
    private let waveNote = NSTextField(labelWithString: "")
    private var knobs: [RytmKnob] = []
    private let machineButton = NSPopUpButton()
    private var sections: RytmSectionStack!
    private let samplingView = FlippedView(), libraryView = FlippedView(), driveView = FlippedView()
    private let sourceButton = NSPopUpButton(), monitorKey = NSButton()
    private let thresholdKnob = RytmKnob(), lengthKnob = RytmKnob()
    private let table = NSTableView(), driveTable = NSTableView()
    private let drivePathLabel = NSTextField(labelWithString: "")
    private var preview: AVAudioPlayer?
    private var previewStop: DispatchWorkItem?
    private var loaded: (identity: String, sample: RytmLocalSample)?
    /// The last sample read from the +Drive (cached WAV), by +Drive key.
    private var deviceSample: (key: String, sample: RytmLocalSample)?
    /// +Drive state: a download in flight, failures per key, slot-name resolution, the open folder.
    private var downloading: (key: String, progress: Double)?
    private var downloadErrors: [String: String] = [:]
    private var namesBusy = false, namesProgress = (0, 0), namesError: String?
    private var driveFolder = "/", driveEntries: [RytmDriveEntry] = [], driveBusy = false, driveError: String?
    private var active = false
    private var playKey: NSButton!, previewKey: NSButton!
    /// PLAY ON RYTM played this track (the panel's AUTO CUE routes CUE to it).
    var auditioned: ((Int) -> Void)?

    init(mixer: RytmMixerLink) {
        link = RytmSamplerLink(mixer: mixer)
        super.init()
        link.wantsPattern = page == .trig
        build()
        link.changed = { [weak self] in self?.refresh() }
        link.statusChanged = { [weak self] text in self?.say(text) }
        refresh()
    }
    func activate() { active = true; link.setActive(true); refresh(); loadDriveIfNeeded() }
    func deactivate() { active = false; link.setActive(false); preview?.stop() }

    // MARK: Building

    private func key(_ title: String, _ action: Selector, tag: Int = 0, size: CGFloat = 10) -> NSButton {
        rytmPanelKey(title, target: self, action: action, tag: tag, size: size)
    }
    private func label(_ field: NSTextField, size: CGFloat = 10) { field.font = octaFont(size); field.textColor = .secondaryLabelColor; field.isSelectable = false }
    /// A full-width row of equal keys, tagged 0…n−1.
    private func keyRow(_ titles: [String], _ action: Selector, y: CGFloat, height: CGFloat, in parent: NSView, x: CGFloat? = nil, width: CGFloat? = nil) -> [NSButton] {
        let m = RytmSamplerMetrics.self, left = x ?? m.margin, span = width ?? m.width - 2 * m.margin
        let count = CGFloat(titles.count), keyWidth = (span - (count - 1) * 6) / count
        return titles.enumerated().map { index, title in
            let button = key(title, action, tag: index, size: 10)
            button.frame = NSRect(x: left + CGFloat(index) * (keyWidth + 6), y: y, width: keyWidth, height: height)
            parent.addSubview(button); return button
        }
    }
    private func build() {
        let m = RytmSamplerMetrics.self, inner = m.width - 2 * m.margin
        let trackWidth = (inner - 11 * 4) / 12
        for track in 0..<12 {
            let button = key(rytmPadName(track), #selector(trackClicked(_:)), tag: track, size: 15)
            button.frame = NSRect(x: m.margin + CGFloat(track) * (trackWidth + 4), y: m.tracksTop, width: trackWidth, height: 34)
            view.addSubview(button); trackKeys.append(button)
        }
        label(info); info.frame = NSRect(x: m.margin, y: m.infoTop, width: inner, height: 16); view.addSubview(info)
        waveform.frame = NSRect(x: m.margin, y: m.waveTop, width: inner, height: m.waveHeight)
        waveform.onMarker = { [weak self] isStart, value in self?.markerMoved(isStart: isStart, value: value) }
        waveform.onDrop = { [weak self] url in self?.linkFile(url) }
        waveform.appearance = NSAppearance(named: .darkAqua) // the waveform is a screen in either finish
        view.addSubview(waveform)
        var x = m.margin
        playKey = key("PLAY ON RYTM", #selector(playClicked)); previewKey = key("PREVIEW", #selector(previewClicked))
        for (button, width) in [(playKey!, 110), (previewKey!, 84), (key("LOAD FILE…", #selector(loadClicked)), 96),
                                (key("−", #selector(zoomOut), size: 15), 34), (key("+", #selector(zoomIn), size: 15), 34)] as [(NSButton, CGFloat)] {
            button.frame = NSRect(x: x, y: m.toolsTop, width: width, height: 28); view.addSubview(button); sampleTools.append(button); x += width + 6
        }
        playKey.toolTip = "Plays the track on the Rytm (note 36, default pitch, on its MIDI channel), as its pad would."
        label(waveNote); waveNote.alignment = .right; waveNote.lineBreakMode = .byTruncatingMiddle
        waveNote.frame = NSRect(x: x + 6, y: m.toolsTop + 6, width: m.width - m.margin - x - 6, height: 16); view.addSubview(waveNote)
        sampleTools += [waveform, waveNote]
        // The six track pages on the left, then a separator and the SAMPLING · LIBRARY · FX group.
        let editingWidth = inner * 0.62, toolsX = m.margin + editingWidth + 22
        pageKeys = keyRow(RytmSamplerPage.editing.map(\.title), #selector(pageClicked(_:)), y: m.pagesTop, height: 30, in: view, width: editingWidth)
            + keyRow(RytmSamplerPage.tools.map(\.title), #selector(pageClicked(_:)), y: m.pagesTop, height: 30, in: view,
                     x: toolsX, width: m.width - m.margin - toolsX)
        for (button, page) in zip(pageKeys, RytmSamplerPage.editing + RytmSamplerPage.tools) { button.tag = page.rawValue }
        (pageKeys.first { $0.tag == RytmSamplerPage.sections.rawValue }?.cell as? OctaKeyCell)?.fontSize = 8 // the longest title in the row
        let groupMark = NSBox(frame: NSRect(x: m.margin + editingWidth + 10, y: m.pagesTop + 4, width: 1, height: 22))
        groupMark.boxType = .separator; view.addSubview(groupMark)
        let help: [RytmSamplerPage: String] = [
            .sections: "SECTIONS: the track's parameters in ten sections you open or close; double-click or Return shows one full size.",
            .trig: "TRIG: what the track's note trigs do (pattern data, not the sound): note, velocity, length, probability, SYN / SMP / ENV / LFO trigs, EUCLID and RETRIG.",
            .src: "SRC: the track's machine and its synthesis parameters (not the sampler's recording source; that is on SAMPLING).",
            .sample: "SMPL: sample slot, waveform, start / end, tune, fine tune, bit reduction, loop and level.",
            .filter: "FLTR: filter type, cutoff, resonance and the filter envelope.",
            .amp: "AMP: amp envelope, overdrive, delay / reverb sends, pan and volume.",
            .lfo: "LFO: the track LFO (speed, multiplier, fade, destination, wave, phase, mode, depth).",
            .sampling: "The Rytm's sampler: recording source, threshold, monitoring and length.",
            .library: "Project sample slots and the +Drive browser.",
            .fx: "The kit's FX track (delay, reverb, distortion, compressor, FX LFO) on the Rytm's FX MIDI channel.",
        ]
        for button in pageKeys { button.toolTip = RytmSamplerPage(rawValue: button.tag).flatMap { help[$0] } }
        let knobWidth = inner / 8
        for index in 0..<8 {
            let knob = RytmKnob()
            knob.frame = NSRect(x: m.margin + CGFloat(index) * knobWidth, y: m.knobsTop, width: knobWidth, height: m.knobHeight)
            knob.onChange = { [weak self] value in self?.knobTurned(index, value) }
            let reference = NSTextField(labelWithString: ""); label(reference, size: 8); reference.alignment = .center
            reference.maximumNumberOfLines = 2
            view.addSubview(knob); knobs.append(knob); view.addSubview(reference); references.append(reference)
        }
        machineButton.target = self; machineButton.action = #selector(machineChosen)
        machineButton.frame = NSRect(x: m.margin, y: m.contentTop + 2, width: 240, height: 24); machineButton.font = octaFont(10)
        view.addSubview(machineButton)
        fxKeys = keyRow(rytmFXPages.map(\.title), #selector(fxPageClicked(_:)), y: m.contentTop, height: 28, in: view)
        trigKeys = keyRow(rytmTrigPages(track: 0).map(\.title), #selector(trigPageClicked(_:)), y: m.contentTop, height: 28, in: view, width: inner * 0.62)
        label(pageNote); pageNote.frame = NSRect(x: m.margin, y: m.knobsTop + m.knobHeight + m.referenceHeight + 8, width: inner, height: 140)
        view.addSubview(pageNote)
        buildSampling(); buildLibrary(); buildDrive()
        sections = RytmSectionStack(link: link, frame: NSRect(x: m.margin, y: m.contentTop, width: inner, height: m.contentHeight))
        sections.onFocus = { [weak self] section in self?.focus(section) }
        sections.onStatus = { [weak self] text in self?.say(text) }
        view.addSubview(sections)
        label(status); status.frame = NSRect(x: m.margin, y: m.statusTop, width: inner, height: 28); view.addSubview(status)
    }
    private func buildSampling() {
        let m = RytmSamplerMetrics.self, inner = m.width - 2 * m.margin
        samplingView.frame = NSRect(x: m.margin, y: m.contentTop, width: inner, height: m.contentHeight); view.addSubview(samplingView)
        let sourceTitle = NSTextField(labelWithString: octaPixelText("SRC")); label(sourceTitle); sourceTitle.frame = NSRect(x: 0, y: 6, width: 40, height: 16)
        sourceButton.addItems(withTitles: rytmSamplerSources); sourceButton.font = octaFont(10)
        sourceButton.target = self; sourceButton.action = #selector(sourceChosen)
        sourceButton.frame = NSRect(x: 40, y: 2, width: 110, height: 24)
        monitorKey.title = "MON"; monitorKey.target = self; monitorKey.action = #selector(monitorClicked)
        let cell = OctaKeyCell(); cell.fontSize = 10; cell.lightColor = .systemGreen; applyOctaCell(monitorKey, cell); monitorKey.setButtonType(.momentaryPushIn)
        monitorKey.frame = NSRect(x: 160, y: 0, width: 70, height: 28)
        monitorKey.toolTip = "Sampler MON on the Rytm: its inputs are heard on its own outputs."
        thresholdKnob.param = RytmParam("THR", cc: 0, nrpn: 0, offset: 0)
        lengthKnob.param = RytmParam("RLEN", cc: 0, nrpn: 0, offset: 0, range: 0...8, format: .list(rytmRecordLengths))
        thresholdKnob.frame = NSRect(x: 0, y: 36, width: inner / 8, height: 104); lengthKnob.frame = NSRect(x: inner / 8, y: 36, width: inner / 8, height: 104)
        thresholdKnob.onChange = { [weak self] value in self?.settingChanged(0x1D, value) }
        lengthKnob.onChange = { [weak self] value in self?.settingChanged(0x820, value) }
        let note = NSTextField(wrappingLabelWithString: octaPixelText(
            "ARM / RECORD / STOP, TRIM, PREVIEW, SAVE and ASSIGN exist only on the machine (no MIDI command), so there are no such buttons here. " +
            "In the SAMPLING menu: [YES] arms (THR starts it), [FUNC]+[YES] records at once, [YES] stops; knobs A / C trim, [FUNC]+[YES] previews, " +
            "[YES] trims, [YES] saves to +Drive /recorded, then a [PAD] assigns it. Direct: [SAMPLING]+[YES] arms, [FUNC]+[SAMPLING] starts / stops. " +
            "MON does nothing for an internal track or MAIN source unless that track is routed off MAIN. SRC, MON, THR and RLEN are written to the " +
            "Rytm's settings and confirmed by read-back. To record the Rytm on the Mac instead, use RECORDER."))
        label(note); note.frame = NSRect(x: inner / 4 + 12, y: 36, width: inner * 3 / 4 - 12, height: 150)
        let recorder = key("OPEN RECORDER", #selector(recorderClicked)); recorder.frame = NSRect(x: inner - 130, y: 0, width: 130, height: 28)
        [sourceTitle, sourceButton, monitorKey, thresholdKnob, lengthKnob, note, recorder].forEach(samplingView.addSubview)
    }
    private func makeTable(_ table: NSTableView, columns: [(String, String, CGFloat)], in parent: NSView, frame: NSRect) {
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); column.title = title; column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self; table.rowHeight = 17; table.usesAlternatingRowBackgroundColors = true
        table.target = self
        let scroll = NSScrollView(frame: frame)
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .lineBorder
        scroll.appearance = NSAppearance(named: .darkAqua) // a screen-like list in either finish
        parent.addSubview(scroll)
    }
    /// LIBRARY = PROJECT SLOTS (the project's 127 sample slots, assignable to the track) | +DRIVE (read-only browser).
    private func buildLibrary() {
        let m = RytmSamplerMetrics.self, inner = m.width - 2 * m.margin
        libraryKeys = keyRow(["PROJECT SLOTS", "+DRIVE"], #selector(libraryPageClicked(_:)), y: m.contentTop, height: 28, in: view, width: 300)
        libraryKeys[1].toolTip = "Browse the Rytm's +Drive (read-only) and preview its samples on the Mac."
        let height = m.contentHeight - 34
        libraryView.frame = NSRect(x: m.margin, y: m.contentTop + 34, width: inner, height: height); view.addSubview(libraryView)
        makeTable(table, columns: [("slot", "SLOT", 34), ("name", "+DRIVE FILE", 196), ("seconds", "SEC", 42), ("tracks", "USED BY", 74), ("file", "LOCAL FILE", 120)],
                  in: libraryView, frame: NSRect(x: 0, y: 0, width: 500, height: height - 44))
        table.registerForDraggedTypes([.fileURL]); table.doubleAction = #selector(assignClicked)
        var y: CGFloat = 0
        for (title, action) in [("REFRESH FROM RYTM", #selector(refreshNamesClicked)), ("ASSIGN TO TRACK", #selector(assignClicked)),
                                ("PREVIEW", #selector(previewClicked)), ("LINK FILE TO SLOT…", #selector(linkSlotClicked)),
                                ("PREPARE FILES…", #selector(prepareClicked)), ("SHOW PREPARED", #selector(showPreparedClicked)),
                                ("OPEN TRANSFER", #selector(openTransferClicked))] {
            let button = key(title, action); button.frame = NSRect(x: 510, y: y, width: inner - 510, height: 26)
            libraryView.addSubview(button); y += 32
        }
        let pools = NSTextField(wrappingLabelWithString: octaPixelText(rytmLibraryNote)); label(pools, size: 9)
        pools.frame = NSRect(x: 0, y: height - 40, width: inner, height: 40); libraryView.addSubview(pools)
    }
    private func buildDrive() {
        let m = RytmSamplerMetrics.self, inner = m.width - 2 * m.margin, height = m.contentHeight - 34
        driveView.frame = NSRect(x: m.margin, y: m.contentTop + 34, width: inner, height: height); view.addSubview(driveView)
        label(drivePathLabel); drivePathLabel.lineBreakMode = .byTruncatingHead
        drivePathLabel.frame = NSRect(x: 0, y: 0, width: 500, height: 16); driveView.addSubview(drivePathLabel)
        makeTable(driveTable, columns: [("name", "NAME", 330), ("seconds", "SEC", 60), ("size", "SIZE", 84)],
                  in: driveView, frame: NSRect(x: 0, y: 20, width: 500, height: height - 20))
        driveTable.doubleAction = #selector(driveOpenClicked)
        var y: CGFloat = 20
        for (title, action) in [("OPEN FOLDER", #selector(driveOpenClicked)), ("UP", #selector(driveUpClicked)),
                                ("REFRESH +DRIVE", #selector(driveRefreshClicked)), ("PREVIEW", #selector(previewClicked))] {
            let button = key(title, action); button.frame = NSRect(x: 510, y: y, width: inner - 510, height: 26)
            driveView.addSubview(button); y += 32
        }
    }

    // MARK: Refresh

    private var params: [RytmParam?] {
        switch page {
        case .trig: return rytmTrigPages(track: track)[safe: trigPage]?.params ?? []
        case .src: return link.machine(track: track)?.slots ?? Array(repeating: nil, count: 8)
        case .sample: return rytmSampleParams
        case .filter: return rytmFilterParams
        case .amp: return rytmAmpParams
        case .lfo: return rytmLFOParams
        case .fx: return rytmFXPages[safe: fxPage]?.params ?? []
        case .sampling, .library, .sections: return []
        }
    }
    /// The slot the track plays and its settings-table entry (nil when SMP is OFF or not read yet).
    private func slotEntry(_ number: Int?) -> RytmSampleSlot? { number.flatMap { number in link.slots.first { $0.number == number } } }
    private func sampleName(slot number: Int?) -> String? {
        slotEntry(number).flatMap(drive.path(for:)).map { ($0 as NSString).lastPathComponent }
    }
    func refresh() {
        // Clicks can latch `state` (the key cell draws it as lit); only `lit` shows the selection here.
        for button in trackKeys + pageKeys + fxKeys + trigKeys + libraryKeys + [monitorKey] where button.state != .off { button.state = .off; button.needsDisplay = true }
        for button in trackKeys { setOctaLit(button, button.tag == track) }
        for button in pageKeys { setOctaLit(button, button.tag == page.rawValue) }
        for button in fxKeys { setOctaLit(button, button.tag == fxPage); button.isHidden = page != .fx }
        for button in trigKeys { setOctaLit(button, button.tag == trigPage); button.isHidden = page != .trig }
        for button in libraryKeys { setOctaLit(button, (button.tag == 1) == libraryShowsDrive); button.isHidden = page != .library }
        let blocker = link.blocker(track: editTrack)
        let machine = link.machine(track: track)
        let slot = link.sampleSlot(track: track)
        let channelText = link.channel(track: track).map { "CH \($0 + 1)" } ?? "NO CH"
        let readAge = link.lastKitRead > 0 ? Date.timeIntervalSinceReferenceDate - link.lastKitRead : nil
        let freshness = readAge.map { $0 < 3 ? "READ FROM RYTM" : String(format: "LAST READ %.0f S AGO", $0) } ?? "NOT READ YET"
        let slotText = slot.map { $0 == 0 ? "OFF" : "\($0)" + (sampleName(slot: $0).map { " " + $0 } ?? "") } ?? "--"
        if page == .fx {
            let fxChannel = link.channel(track: rytmFXTrack).map { "CH \($0 + 1)" } ?? "NO CH"
            info.stringValue = octaPixelText("FX TRACK · \(rytmFXPages[safe: fxPage]?.title ?? "") · \(fxChannel) · \(link.kitName.isEmpty ? "" : link.kitName + " · ")\(freshness)")
        } else if page == .trig {
            let patternAge = link.lastPatternRead > 0 ? Date.timeIntervalSinceReferenceDate - link.lastPatternRead : nil
            let patternFreshness = patternAge.map { $0 < 3 ? "PATTERN READ FROM RYTM" : String(format: "PATTERN READ %.0f S AGO", $0) } ?? "PATTERN NOT READ YET"
            let blockTitle = rytmTrigPages(track: track)[safe: trigPage]?.title ?? ""
            info.stringValue = octaPixelText("\(rytmPadName(track)) · TRIG · \(blockTitle) · \(channelText) · \(patternFreshness)")
        } else {
            info.stringValue = octaPixelText("\(rytmPadName(track)) · \(machine?.name ?? "--") · SMP \(slotText) · \(channelText) · \(link.kitName.isEmpty ? "" : link.kitName + " · ")\(freshness)")
        }
        refreshKnobs(blocker: blocker)
        machineButton.isHidden = page != .src
        if page == .src { refreshMachineMenu(machine: machine, blocker: blocker) }
        sampleTools.forEach { $0.isHidden = page != .sample }
        samplingView.isHidden = page != .sampling
        sections.isHidden = page != .sections
        if page == .sections { sections.refresh(track: track) }
        libraryView.isHidden = page != .library || libraryShowsDrive; driveView.isHidden = page != .library || !libraryShowsDrive
        pageNote.isHidden = !page.isKnobPage || page == .sample
        pageNote.stringValue = octaPixelText(pageFacts)
        if page == .sampling { refreshSampling() }
        if page == .library { libraryShowsDrive ? refreshDrivePage() : reloadKeepingSelection(table) }
        resolveNamesIfNeeded()
        refreshWaveform()
        // Auditioning needs only MIDI notes, so PLAY stays usable while PARAM RECEIVE blocks editing.
        playKey.isEnabled = link.auditionBlocker(track: track) == nil
        if let blocker, status.stringValue.isEmpty || !link.connected { status.stringValue = octaPixelText(blocker) }
    }
    /// The eight knobs of a knob tab: placed under the waveform on SAMPLE, under the header row elsewhere; each with its
    /// MIDI address below it. A knob shows a value only once the Rytm reported one.
    private func refreshKnobs(blocker: String?) {
        let m = RytmSamplerMetrics.self, top = page == .sample ? m.sampleKnobsTop : m.knobsTop
        let list = params
        for (index, knob) in knobs.enumerated() {
            knob.isHidden = !page.isKnobPage; references[index].isHidden = !page.isKnobPage
            knob.frame.origin.y = top
            references[index].frame = NSRect(x: knob.frame.minX, y: top + m.knobHeight, width: knob.frame.width, height: m.referenceHeight)
            let param = list.indices.contains(index) ? list[index] : nil
            knob.param = param
            let shown = param.map { link.value($0, track: editTrack) }
            knob.value = shown?.value; knob.source = shown?.source ?? .unknown
            knob.enabled = blocker == nil && param?.verified == true
            references[index].stringValue = param.map { octaPixelText(rytmMIDIAddress($0)) } ?? ""
            knob.toolTip = param.map { param in
                let note = !param.hasMIDI ? "No CC / NRPN exists for this parameter: shown from the kit dump, change it on the machine."
                    : !param.readable ? "Its place in the kit dump is not confirmed yet: no value shown, nothing sent."
                    : !param.verified ? "CC order for this machine is not confirmed; disabled."
                    : blocker ?? "Drag or scroll; Shift = fine; ⌥-click = reset."
                return "\(param.name): \(rytmMIDIAddress(param)). \(note) Dot: white = read from the Rytm, orange = sent, red = the Rytm kept another value."
            }
        }
    }
    /// What the open knob tab edits, where it lives and how it is read, for the note under the knobs.
    private var pageFacts: String {
        let fxChannel = link.channel(track: rytmFXTrack).map { "\($0 + 1)" } ?? "OFF"
        switch page {
        case .trig: return trigFacts
        case .src:
            let names = rytmAllowedMachines(track: track).compactMap { rytmMachines[$0]?.name }.joined(separator: ", ")
            return "SRC = the track's analog machine (sound, kit work buffer). Parameter names change with the machine; " +
                "CC 16–23 follow the machine's own order. Machines on \(rytmPadName(track)): \(names)."
        case .filter: return "FILTER = multimode filter + its ADSR (sound, kit work buffer). CC on the track channel, read back from the kit dump."
        case .amp: return "AMP = amp envelope, overdrive, FX sends, pan, volume (sound, kit work buffer). CC on the track channel, read back from the kit dump. " + soundSettingsText
        case .lfo: return "LFO = the track's own LFO (sound, kit work buffer). DST is sent as the CC 105 index; the dump stores another code (both tables measured)."
        case .fx: return rytmFXNote + " FX MIDI channel: \(fxChannel)."
        case .sample, .sampling, .library, .sections: return ""
        }
    }
    /// TRIG page note: what kind of data the open block is, and the track's per-step sequencer data.
    private var trigFacts: String {
        let locks = link.pattern.map { rytmPatternLocks(pattern: $0, track: track) }
        let sequencer = "SEQUENCER (per step, not on this page): " + (locks.map { "\($0.lanes) P-LOCK LANE(S) ON \($0.steps) STEP(S) IN THIS PATTERN. " } ?? "") +
            "Per-step NOT / VEL / LEN / PRB, trig conditions (TRC), micro timing, per-step retrig, accent / swing / slide, sound locks and " +
            "parameter locks are set on the machine by holding a [TRIG] key; the Rytm has no MIDI command for them."
        switch trigPage {
        case 0: return "TRIG DEFAULTS (pattern work buffer, not the kit): what this track's note trigs do unless a step locks it. " +
            "SYN and SMP off on a trig make it a lock trig. PRB has no CC (read only); a trig condition on a step overrides it. CC on the track channel. " + sequencer
        case 1: return "EUCLID (TRIG page 2, pattern): two pulse generators combined by OP. LEN exists only in ADVANCED scale mode (no CC, read only). " +
            "OP's place in the pattern dump is unknown, so it is locked. " + sequencer
        default: return "RETRIG (kit, [RTRG] menu: RATE, LENGTH, VEL CURVE, ALWAYS ON) and TRIGS SETUP / SCALE ([FUNC]+[TRIG]: track speed, " +
            "TRK SEND MIDI, track and global quantize): no CC or NRPN exists for these, so they are shown read only. " + sequencer
        }
    }
    /// The track's menu-only SOUND SETTINGS (no CC / NRPN exists), decoded from its sound: accent @0x5C, mode flags @0x7D
    /// (bit 1 ENV RESET, bit 2 LEGACY FX SEND, bits 4–5 CHROMATIC, bit 6 VEL TO VOL, per libanalogrytm; not measured).
    private var soundSettingsText: String {
        guard let accent = link.soundByte(track: track, offset: 0x5C), let flags = link.soundByte(track: track, offset: 0x7D) else {
            return "SOUND SETTINGS: not read yet."
        }
        let chromatic = ["OFF", "SYNTH", "SAMPLE", "SYN+SMP"][Int(flags >> 4) & 3]
        let on = { (bit: UInt8) in flags & (1 << bit) != 0 ? "ON" : "OFF" }
        return "SOUND SETTINGS (read only, set on the machine): ACCENT \(accent) · CHROMATIC \(chromatic) · ENV RESET \(flags & 2 != 0 ? "FILTER" : "OFF") · " +
            "VEL TO VOL \(on(6)) · LEGACY FX SEND \(on(2))."
    }
    private func reloadKeepingSelection(_ table: NSTableView) {
        let selected = table.selectedRowIndexes
        table.reloadData(); table.selectRowIndexes(selected, byExtendingSelection: false)
    }
    private func refreshMachineMenu(machine: RytmMachine?, blocker: String?) {
        let allowed = rytmAllowedMachines(track: track)
        let titles = allowed.compactMap { rytmMachines[$0]?.name }
        if machineButton.itemTitles != titles { machineButton.removeAllItems(); machineButton.addItems(withTitles: titles) }
        if let machine, let index = allowed.firstIndex(of: machine.id) { machineButton.selectItem(at: index) } else { machineButton.select(nil) }
        machineButton.isEnabled = blocker == nil && machine != nil
        machineButton.toolTip = "MACHINE (CC 15). Only machines this track can load are listed. Switching rewrites the SRC values; you are asked first."
    }
    private func refreshSampling() {
        let mixer = link.mixer, ready = mixer.settingsReady && link.connected
        if Int(mixer.samplerSource) < rytmSamplerSources.count { sourceButton.selectItem(at: Int(mixer.samplerSource)) } else { sourceButton.select(nil) }
        sourceButton.isEnabled = ready && !mixer.settingsWritePending
        setOctaLit(monitorKey, ready && mixer.samplerMonitor)
        monitorKey.isEnabled = ready && !mixer.settingsWritePending
        for (knob, value) in [(thresholdKnob, link.threshold), (lengthKnob, link.recordLength)] {
            knob.value = value; knob.source = value == nil ? .unknown : mixer.settingsWritePending ? .sent : .confirmed
            knob.enabled = ready && !mixer.settingsWritePending
        }
    }
    private func refreshDrivePage() {
        let state = driveBusy ? "READING…" : driveError.map { "ERROR: " + $0 } ?? "\(driveEntries.count) ITEMS"
        drivePathLabel.stringValue = octaPixelText("+DRIVE \(driveFolder) · \(state)")
        drivePathLabel.toolTip = driveError
    }

    /// Asks the Rytm for the +Drive file of every slot whose name is not known yet (after each settings read, until it fails).
    private func resolveNamesIfNeeded() {
        guard active, !namesBusy, namesError == nil, link.connected, link.slots.contains(where: { drive.paths[RytmDriveLink.key($0)] == nil }) else { return }
        namesBusy = true
        drive.resolveNames(link.slots, progress: { [weak self] done, total in
            guard let self else { return }
            self.namesProgress = (done, total); self.reloadKeepingSelection(self.table)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.namesBusy = false
            if case .failure(let error) = result { self.namesError = error.localizedDescription; self.say("Slot names: " + error.localizedDescription) }
            self.refresh()
        })
    }

    /// What the waveform shows now: the +Drive key and path (path nil = not resolved or no file), a title, and whether
    /// the STA / END markers belong to it (only the selected track's own sample).
    private func waveTarget() -> (key: String, path: String?, slot: RytmSampleSlot?, title: String, markers: Bool)? {
        switch shown {
        case .file(let entry):
            return (RytmDriveLink.key(hash: entry.hash, size: entry.size), entry.path, nil, entry.path, false)
        case .slot(let number):
            guard let entry = slotEntry(number) else { return nil }
            return (RytmDriveLink.key(entry), drive.path(for: entry), entry, "SLOT \(number)", number == link.sampleSlot(track: track))
        case .track:
            guard let number = link.sampleSlot(track: track), number > 0, let entry = slotEntry(number) else { return nil }
            return (RytmDriveLink.key(entry), drive.path(for: entry), entry, "SLOT \(number)", true)
        }
    }
    private func refreshWaveform() {
        let target = waveTarget()
        let markers = target?.markers ?? (shown == .track)
        let sta = rytmSampleParams[4], end = rytmSampleParams[5], loop = rytmSampleParams[6]
        waveform.start = markers ? link.value(sta, track: track).value : nil
        waveform.end = markers ? link.value(end, track: track).value : nil
        waveform.loop = markers && link.value(loop, track: track).value == 1
        waveform.editable = markers && link.blocker(track: track) == nil
        // The Rytm plays the region backwards when END is before STA (manual: SMPL END).
        let direction = markers ? waveform.start.flatMap { start in waveform.end.map { $0 < start ? " · REV" : " · FWD" } } ?? "" : ""
        // 1. The Rytm's own sample, read from the +Drive.
        if let target, let path = target.path {
            if deviceSample?.key != target.key {
                let cached = RytmDriveLink.cachedFile(key: target.key)
                if FileManager.default.fileExists(atPath: cached.path), let sample = try? RytmLocalSample(url: cached) { deviceSample = (target.key, sample) }
                else if downloadErrors[target.key] == nil && downloading?.key != target.key && active { startDownload(path: path, key: target.key) }
            }
            if let device = deviceSample, device.key == target.key {
                waveform.sample = device.sample; previewKey.isEnabled = true
                waveNote.stringValue = octaPixelText("RYTM +DRIVE \(path) · " + String(format: "%.2f S", Double(device.sample.frames48k) / 48_000) + direction)
                waveNote.toolTip = "Read from the Rytm's +Drive over USB-MIDI (Elektron transfer protocol): the machine's own sample data."
                return
            }
        }
        // 2. A local file the user linked (only for the track's slot), clearly labelled as local.
        let identity = target?.slot?.identity
        if let identity, let path = linkedFiles[identity] {
            if loaded?.identity != identity || loaded?.sample.url.path != path {
                loaded = (try? RytmLocalSample(url: URL(fileURLWithPath: path))).map { (identity, $0) }
            }
        } else { loaded = nil }
        waveform.sample = loaded?.sample
        previewKey.isEnabled = loaded != nil
        waveform.emptyText = waveStateText(target)
        guard let sample = loaded?.sample, let slot = target?.slot else { waveNote.stringValue = ""; return }
        let match = abs(slot.pcmBytes / 2 - sample.frames48k) <= 2 ? "LENGTH MATCHES SLOT" : "LENGTH DIFFERS FROM SLOT"
        waveNote.stringValue = octaPixelText("LOCAL FILE \(sample.url.lastPathComponent) · \(match)" + direction)
        waveNote.toolTip = "A local file you linked to this slot, not read from the Rytm. The length check compares it at 48 kHz with the slot's size (16-bit mono)."
    }
    /// The waveform's message while there is nothing to draw: loading, error, or why.
    private func waveStateText(_ target: (key: String, path: String?, slot: RytmSampleSlot?, title: String, markers: Bool)?) -> String {
        guard let target else {
            if shown == .track, link.sampleSlot(track: track) == 0 { return "SMP is OFF on this track." }
            return link.connected ? "Waiting for the Rytm's sound and slot table…" : "Rytm MIDI is disconnected."
        }
        if let error = downloadErrors[target.key] { return "\(target.title): \(error)" }
        if let download = downloading, download.key == target.key { return String(format: "Reading \(target.title) from the Rytm +Drive… %.0f%%", download.progress * 100) }
        if target.path == nil {
            if let error = namesError { return "\(target.title): \(error)" }
            if namesBusy { return "Looking up \(target.title) on the +Drive… \(namesProgress.0) / \(namesProgress.1)" }
            if let slot = target.slot, drive.paths[RytmDriveLink.key(slot)] == "" {
                return "\(target.title): the +Drive has no file with this hash (deleted or renamed). Drop a local file to show it."
            }
            return "\(target.title): waiting for the +Drive…"
        }
        return "\(target.title): waiting for the +Drive…"
    }
    private func startDownload(path: String, key: String) {
        if downloading != nil { drive.cancelDownloads() }
        downloading = (key, 0)
        drive.sample(path: path, key: key, progress: { [weak self] fraction in
            guard let self, self.downloading?.key == key else { return }
            self.downloading = (key, fraction); self.waveform.emptyText = self.waveStateText(self.waveTarget())
            self.waveform.needsDisplay = true
        }, completion: { [weak self] result in
            guard let self else { return }
            if self.downloading?.key == key { self.downloading = nil }
            switch result {
            case .success(let url):
                if let sample = try? RytmLocalSample(url: url) { self.deviceSample = (key, sample) } else { self.downloadErrors[key] = "the downloaded file could not be read." }
            case .failure(RytmDriveError.cancelled): break
            case .failure(let error): self.downloadErrors[key] = error.localizedDescription
            }
            self.refresh()
        })
    }
    private func say(_ text: String) { status.stringValue = octaPixelText(text) }

    // MARK: Actions

    @objc private func trackClicked(_ sender: NSButton) { select(track: sender.tag); trackChanged?(track) }
    /// Shows `track`'s sound (a PLAY pad press or a track key here).
    func select(track newTrack: Int) {
        guard newTrack != track || shown != .track else { return }
        track = newTrack; shown = .track; status.stringValue = ""; refresh()
    }
    @objc private func pageClicked(_ sender: NSButton) { open(RytmSamplerPage(rawValue: sender.tag) ?? .sample) }
    private func open(_ newPage: RytmSamplerPage) {
        page = newPage
        if page != .library { shown = .track }
        if page == .trig { link.requestPattern() }
        loadDriveIfNeeded(); refresh()
    }
    /// Opens or closes every section; used by the offscreen renders.
    func setAllSectionsExpanded(_ open: Bool) { sections.setAllExpanded(open); refresh() }
    /// A section's focused view: its full SOUND page (and block), or the PADS mode that inspects it.
    func focus(_ section: RytmSection) {
        switch section.focus {
        case .page(let target, let block):
            if target == .trig { trigPage = block } else if target == .fx { fxPage = block }
            if target == .library { libraryShowsDrive = false }
            open(target)
            say("\(section.title) full size on \(target.title). The SECTIONS key returns to all sections.")
        case .padMode(let mode): showPadMode?(mode)
        }
    }
    /// Opens a page (and its TRIG / FX block or LIBRARY sub-page) without a click; used by the offscreen renders.
    func showPage(_ newPage: RytmSamplerPage, block: Int = 0, drive: Bool = false) {
        page = newPage; libraryShowsDrive = drive
        if newPage == .trig { trigPage = block } else if newPage == .fx { fxPage = block }
        refresh()
    }
    // MARK: Keyboard (RytmKeyboardHost.swift): the same knobs and pages a click uses.

    /// Next / previous knob page (TRIG, SRC, SMPL, FLTR, AMP, LFO, FX). - Returns: status text.
    func keyboardStepPage(_ step: Int) -> String {
        let pages = RytmSamplerPage.allCases.filter(\.isKnobPage)
        let next = pages[((pages.firstIndex(of: page) ?? 0) + step + pages.count) % pages.count]
        page = next; shown = .track
        if next == .trig { link.requestPattern() }
        refresh()
        return "SOUND › \(next.title)"
    }
    /// - Parameter index: encoder 0–7. - Returns: its parameter and shown value, or nil when the slot is empty.
    func keyboardEncoder(_ index: Int) -> RytmEncoderInfo? {
        guard page.isKnobPage, let knob = knobs[safe: index], let param = knob.param else { return nil }
        return RytmEncoderInfo(label: "\(page.title) \(param.label)", value: knob.value, range: param.range)
    }
    /// Turns encoder `index` like a scroll tick (the knob sends its CC / NRPN). - Returns: status text.
    func keyboardNudge(_ index: Int, steps: Int, coarse: Bool) -> String {
        keyboardKnob(index) { $0.nudge(steps: steps, coarse: coarse) }
    }
    /// Encoder `index` to its reset value, as ⌥-click. - Returns: status text.
    func keyboardReset(_ index: Int) -> String { keyboardKnob(index) { $0.reset() } }
    private func keyboardKnob(_ index: Int, _ change: (RytmKnob) -> Void) -> String {
        guard page.isKnobPage, let knob = knobs[safe: index], let param = knob.param else { return "Encoder \(index + 1): no parameter on \(page.title)." }
        guard knob.enabled else { return "\(page.title) \(param.label): not editable from the Mac now (see its knob's tooltip)." }
        change(knob)
        return "\(page.title) \(param.label) = \(param.display(knob.value)) · sent as \(rytmMIDIAddress(param)) · knob dot white = Rytm confirmed"
    }
    @objc private func fxPageClicked(_ sender: NSButton) { fxPage = sender.tag; refresh() }
    @objc private func trigPageClicked(_ sender: NSButton) { trigPage = sender.tag; refresh() }
    @objc private func libraryPageClicked(_ sender: NSButton) { libraryShowsDrive = sender.tag == 1; loadDriveIfNeeded(); refresh() }
    private func loadDriveIfNeeded() {
        if active && page == .library && libraryShowsDrive && driveEntries.isEmpty && !driveBusy { loadFolder(driveFolder) }
    }
    private func knobTurned(_ index: Int, _ value: Int) {
        guard let param = params[safe: index] ?? nil else { return }
        if let problem = link.set(param, track: editTrack, value: value) { say(problem) }
        if page == .sample && [0x34, 0x36, 0x38].contains(param.offset) { refreshWaveform() }
    }
    private func markerMoved(isStart: Bool, value: Int) {
        if let problem = link.set(rytmSampleParams[isStart ? 4 : 5], track: track, value: value) { say(problem) }
    }
    @objc private func machineChosen() {
        let allowed = rytmAllowedMachines(track: track)
        guard machineButton.indexOfSelectedItem >= 0, let current = link.machine(track: track) else { return }
        let id = allowed[machineButton.indexOfSelectedItem]
        guard id != current.id else { return }
        let alert = NSAlert()
        alert.messageText = "Switch \(rytmPadName(track)) to \(rytmMachines[id]?.name ?? "")?"
        alert.informativeText = "This changes the machine in the Rytm's kit work buffer (CC 15). Its SRC values change with it. The saved kit is untouched until you save on the Rytm."
        alert.addButton(withTitle: "Switch"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { say(link.setMachine(id, track: track) ?? "Machine change sent; waiting for read-back.") }
        refresh()
    }
    @objc private func playClicked() {
        let problem = link.audition(track: track)
        if problem == nil { auditioned?(track) }
        say(problem ?? "Playing \(rytmPadName(track)) on the Rytm.")
    }
    /// Plays what the waveform shows on the Mac: the +Drive sample (or the linked local file), between STA and END when
    /// the markers belong to it.
    @objc private func previewClicked() {
        guard let sample = waveform.sample else { say("Nothing to preview: no sample read from the Rytm and no local file linked."); return }
        preview?.stop(); previewStop?.cancel()
        guard let player = try? AVAudioPlayer(contentsOf: sample.url) else { say("Could not play the sample on the Mac."); return }
        let full = Double(RytmWaveformView.fullScale)
        let sta = Double(waveform.start ?? 0) / full, end = Double(waveform.end ?? RytmWaveformView.fullScale) / full
        let from = min(sta, end) * player.duration, length = max(0.02, abs(end - sta) * player.duration)
        player.currentTime = from; player.play(); preview = player
        let stop = DispatchWorkItem { [weak player] in player?.stop() }
        DispatchQueue.main.asyncAfter(deadline: .now() + length, execute: stop); previewStop = stop
        let source = sample.url.path.hasPrefix(RytmDriveLink.cacheFolder.path) ? "the Rytm's sample (read from +Drive)" : sample.url.lastPathComponent
        say("Mac preview of \(source)\(end < sta ? " (played forward; the Rytm plays this region reversed)" : "").")
    }
    @objc private func loadClicked() {
        guard let url = chooseAudioFile() else { return }
        linkFile(url)
    }
    @objc private func zoomIn() { waveform.setZoom(waveform.zoom * 2) }
    @objc private func zoomOut() { waveform.setZoom(waveform.zoom / 2) }
    private func chooseAudioFile() -> URL? {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.audio]; panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    /// Links a local file to the sample the selected track plays, for the waveform only.
    private func linkFile(_ url: URL, slot: Int? = nil) {
        let number = slot ?? link.sampleSlot(track: track) ?? 0
        let identity = slot.flatMap { number in link.slots.first { $0.number == number }?.identity } ?? link.sampleIdentity(track: track)
        guard number > 0, let identity else { say("Pick a track that plays a sample (SMP not OFF) first."); return }
        guard (try? RytmLocalSample(url: url)) != nil else { say("Could not read \(url.lastPathComponent) as audio."); return }
        linkedFiles[identity] = url.path; loaded = nil
        say("\(url.lastPathComponent) linked to slot \(number) for display (used when the +Drive copy cannot be read). Nothing was sent to the Rytm.")
        refresh()
    }
    @objc private func monitorClicked() { link.mixer.setSamplerMonitor(!link.mixer.samplerMonitor); say("MON sent; waiting for the Rytm to confirm."); refresh() }
    @objc private func sourceChosen() {
        let index = sourceButton.indexOfSelectedItem
        guard index >= 0 else { return }
        link.mixer.setSamplerSource(UInt8(index)); say("SRC \(rytmSamplerSources[index]) sent; waiting for the Rytm to confirm."); refresh()
    }
    private func settingChanged(_ offset: Int, _ value: Int) {
        link.mixer.setSamplerSetting(offset, UInt8(value))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.link.requestSettings() }
    }
    @objc private func recorderClicked() { showView?(.recorder) }
    private var selectedSlot: RytmSampleSlot? { link.slots[safe: table.selectedRow] }
    @objc private func assignClicked() {
        guard let slot = selectedSlot else { say("Select a slot in the list first."); return }
        if let problem = link.set(rytmSampleParams[3], track: track, value: slot.number) { say(problem); return }
        say("SMP \(slot.number) sent to \(rytmPadName(track)) (kit work buffer; save on the Rytm to keep it).")
    }
    /// Re-reads the slot table and every slot's +Drive name; failed downloads are retried.
    @objc private func refreshNamesClicked() {
        namesError = nil; downloadErrors.removeAll(); link.requestSettings()
        drive.forgetPaths()
        say("Reading the slot table and +Drive names from the Rytm…"); refresh()
    }
    @objc private func linkSlotClicked() {
        guard let slot = selectedSlot else { say("Select a slot in the list first."); return }
        if let url = chooseAudioFile() { linkFile(url, slot: slot.number) }
    }
    @objc private func prepareClicked() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.audio]; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        prepare(panel.urls)
    }
    private func prepare(_ urls: [URL]) {
        var made = 0, failed: [String] = []
        for url in urls { do { _ = try rytmPrepareForTransfer(url, into: rytmTransferStaging); made += 1 } catch { failed.append(url.lastPathComponent) } }
        say("\(made) file(s) written as 16-bit 48 kHz mono to Rytm Samples To Transfer." + (failed.isEmpty ? "" : " Failed: " + failed.joined(separator: ", ")) +
            " Drag them onto the Rytm in Elektron Transfer; nothing on the Rytm was changed.")
    }
    @objc private func showPreparedClicked() {
        try? FileManager.default.createDirectory(at: rytmTransferStaging, withIntermediateDirectories: true)
        NSWorkspace.shared.open(rytmTransferStaging)
    }
    @objc private func openTransferClicked() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RytmDriveLink.transferBundleID) else { say("Elektron Transfer is not installed."); return }
        say("While Transfer is open SAMPLER cannot read the +Drive; quit Transfer and press REFRESH FROM RYTM afterwards.")
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: +Drive browser

    private func loadFolder(_ folder: String) {
        driveBusy = true; driveError = nil; refreshDrivePage()
        drive.list(folder) { [weak self] result in
            guard let self else { return }
            self.driveBusy = false
            switch result {
            case .success(let entries): self.driveFolder = folder; self.driveEntries = entries
            case .failure(let error): self.driveError = error.localizedDescription
            }
            self.driveTable.reloadData(); self.refresh()
        }
    }
    @objc private func driveOpenClicked() {
        guard let entry = driveEntries[safe: driveTable.selectedRow] else { return }
        if entry.isFolder { loadFolder(entry.path) } else { previewClicked() }
    }
    @objc private func driveUpClicked() {
        guard driveFolder != "/" else { return }
        let parent = (driveFolder as NSString).deletingLastPathComponent
        loadFolder(parent.isEmpty ? "/" : parent)
    }
    @objc private func driveRefreshClicked() { downloadErrors.removeAll(); loadFolder(driveFolder) }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === driveTable ? driveEntries.count : link.slots.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue else { return nil }
        let text: String, dim: Bool
        if tableView === driveTable {
            guard let entry = driveEntries[safe: row] else { return nil }
            switch id {
            case "name": text = entry.isFolder ? entry.name + "/" : entry.name
            case "seconds": text = entry.isFolder ? "" : String(format: "%.2f", entry.seconds)
            default: text = entry.isFolder ? "" : ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file)
            }
            dim = entry.protected && id == "name"
        } else {
            guard let slot = link.slots[safe: row] else { return nil }
            let users = (0..<12).filter { link.sampleSlot(track: $0) == slot.number }.map(rytmPadName).joined(separator: " ")
            let known = drive.paths[RytmDriveLink.key(slot)]
            switch id {
            case "slot": text = "\(slot.number)"
            case "name": text = known.map { $0.isEmpty ? "(not on +Drive)" : String($0.dropFirst()) } ?? (namesError != nil ? "(not read)" : "…")
            case "seconds": text = String(format: "%.2f", slot.seconds)
            case "tracks": text = users
            default: text = linkedFiles[slot.identity].map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            }
            dim = id == "name" && (known ?? "").isEmpty
        }
        let field = NSTextField(labelWithString: text); field.font = octaFont(10); field.lineBreakMode = .byTruncatingMiddle
        if dim { field.textColor = .secondaryLabelColor }
        return field
    }
    /// Selecting a slot or a +Drive file shows its waveform; going back to a parameter page shows the track's sample again.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tableView = notification.object as? NSTableView else { return }
        if tableView === driveTable {
            guard let entry = driveEntries[safe: tableView.selectedRow], !entry.isFolder else { return }
            shown = .file(entry)
        } else {
            guard let slot = link.slots[safe: tableView.selectedRow] else { return }
            shown = .slot(slot.number)
        }
        refreshWaveform()
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        tableView === table ? .copy : []
    }
    /// A Finder file dropped on a slot row links it for display; dropped between rows it is prepared for Transfer.
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard tableView === table, let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        if dropOperation == .on, let slot = link.slots[safe: row] { linkFile(urls[0], slot: slot.number) } else { prepare(urls) }
        return true
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
