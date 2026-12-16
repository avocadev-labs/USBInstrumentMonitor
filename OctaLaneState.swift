import Cocoa
import AVFoundation
import CoreMIDI

/// Octatrack state and hooks behind the shared `LaneControls` panel (docs/PLAN.md 1c).
final class OctaLaneState: LaneMachine {
    unowned let lane: LaneControls
    /// the OctaBAM USB audio interface CoreAudio publishes; nil = AUDIO tab disabled.
    var octaBAM: CoreAudioDeviceInfo?
    /// Octatrack rows: one label and three keys (pair · L · R) per channel pair; a key's tag is its choice index.
    var pairLabels: [NSTextField] = []
    var octaKeys: [NSButton] = []
    var octaModeKeys: [NSButton] = []
    let octaSubtitle = NSTextField(labelWithString: "OCTABAM")
    /// Octatrack: app-wide key monitor for Space = Play / Stop while the pointer is over the panel.
    var spaceKeyMonitor: Any?
    /// Octatrack mono channels picked with Shift-click, each played as its own signal; nil = the single `selectedPair` plays.
    var octaMonoChannels: Set<Int>? = (monitorDefaults.array(forKey: "octaMonoChannels") as? [Int]).map(Set.init) {
        didSet { monitorDefaults.set(octaMonoChannels.map { $0.sorted() }, forKey: "octaMonoChannels") }
    }
    /// Octatrack MIDI output port present: MIDI track keys are green when it is, grey when not.
    var octaMIDIConnected = false
    /// Octatrack MIDI tracks 1–8 (zero-based) selected on the M1–M8 keys; display only, unrelated to USB audio channels and MIDI channel numbers.
    var octaMIDIKeys: [NSButton] = []
    /// Square T1–T8 track keys (tag = the track's pair choice); state comes from `updateOctaPairLabels`.
    var octaTrackKeys: [NSButton] = []
    let octaMIDILabel = NSTextField(labelWithString: "MIDI tracks")
    /// Column header over the right (T5–T8) half of the mirrored grid; `channelLabel` heads the left half.
    let octaRightChannelLabel = NSTextField(labelWithString: "")
    /// AUDIO / MIDI / SAMPLER / REMOTE page keys in the Octatrack header (tag = `octaPage`).
    var octaTabKeys: [NSButton] = []
    /// Opens the SIDETRACK app, at the right of the header on every page.
    var octaSidetrackKey: NSButton?
    /// Octatrack page: 0 = audio routing, 1 = MIDI tracks, 2 = sampler, 3 = remote; first launch follows the old MIDI-page setting.
    var octaPage = monitorDefaults.object(forKey: "octaPage") as? Int ?? (monitorDefaults.bool(forKey: "octaShowsMIDI") ? 1 : 0) {
        didSet { monitorDefaults.set(octaPage, forKey: "octaPage") }
    }
    /// The SAMPLER page, created the first time it is shown (it scans the sample library).
    var octaSampler: OctaSamplerWorkspace?
    /// The REMOTE page (Octatrack Remote), created the first time it is shown so its MIDI client opens only then.
    var octaRemote: OctaRemoteSurface?
    var octaMIDITracks: Set<Int> = Set(monitorDefaults.array(forKey: "octaMIDITracks") as? [Int] ?? []) {
        didSet { monitorDefaults.set(octaMIDITracks.sorted(), forKey: "octaMIDITracks") }
    }
    init(lane: LaneControls) { self.lane = lane }

    var transportEndpoints: (source: () -> MIDIEndpointRef, destination: () -> MIDIEndpointRef)? {
        (source: { OctaMIDIPorts.source(for: .load()) }, destination: { OctaMIDIPorts.destination(for: .load()) })
    }
    func adoptLook(in view: NSView) { lane.adoptOctaLook(in: view); lane.installSpaceTransport() }
    func buildControls(in view: NSView) { lane.buildOctaSettings(in: view) }
    func layout() { lane.layoutOcta() }
    var transportRefresh: Notification.Name? { OctaMIDIPortChoice.changed }
    func refreshDevices() { octaBAM = OctaBAMDetector.current() }
    /// The OctaBAM device CoreAudio identified, matched by UID, never by a loose name.
    func audioDevice(in devices: [AVCaptureDevice], name: String) -> AVCaptureDevice? {
        guard let uid = octaBAM?.uid else { return nil }
        return devices.first { $0.uniqueID == uid }
    }
    var unplugged: (channels: Int, selection: Int, status: String) {
        (20, lane.savedOctaChoice, "No OctaBAM USB audio: AUDIO is off. MIDI and SAMPLER work as usual.")
    }
    var savedChoice: Int { lane.savedOctaChoice }
    func connectedStatus(channelCount: Int) -> String {
        channelCount != 20 ? "Choose a stereo pair. Names depend on the octabam USB layout." : "Choose a channel, then CUE — or press Play on the machine."
    }
    func clearChannelKeys() {
        pairLabels.forEach { $0.removeFromSuperview() }; pairLabels.removeAll()
        octaKeys.forEach { $0.removeFromSuperview() }; octaKeys.removeAll()
    }
    func renderChannelKeys() { lane.renderPairRows() }
    func selectionChanged() {
        for key in octaKeys where lane.choices.indices.contains(key.tag) {
            setOctaChannelLight(key, .audioKey(selected: lane.isOctaSelected(choice: key.tag), assigned: lane.octaAudioAssigned(lane.choices[key.tag])))
        }
        lane.updateOctaPairLabels()
        lane.updateOctaMIDIKeys()
    }
    /// The Shift-picked mono channels joined with +.
    var selectionName: String? {
        guard let channels = octaMonoChannels else { return nil }
        return lane.choices.filter { $0.mono && channels.contains($0.index) }.map { $0.name }.joined(separator: " + ")
    }
    func willSelect(choice: Int) {
        octaMonoChannels = nil
        monitorDefaults.set(choice, forKey: "octaChoice")
    }
    var customMix: [(Int, Float, Float)]? { octaMonoChannels.map(octaMonoMix) }
    func showTransport(_ state: TransportState, hasOutput: Bool) {
        if octaMIDIConnected != hasOutput { octaMIDIConnected = hasOutput; lane.updateSelection() }
        let lights = transportLights(playing: state.playing)
        setOctaLit(lane.transportPlay, lights.play)
        setOctaLit(lane.transportStop, lights.stop)
    }
    func pollDevices() { lane.octaBAMDevicesChanged() }
    func listeningStarted() { lane.applySelection() }
}

/// Keeps the panel code's `octaBAM`-style names working on the Octatrack state object.
extension LaneControls {
    // Safe: only this machine's files reach these names, and they run only on lanes whose machine is an OctaLaneState (makeLane builds it).
    private var octaState: OctaLaneState { machine as! OctaLaneState }
    var octaBAM: CoreAudioDeviceInfo? { get { octaState.octaBAM } set { octaState.octaBAM = newValue } }
    var pairLabels: [NSTextField] { get { octaState.pairLabels } set { octaState.pairLabels = newValue } }
    var octaKeys: [NSButton] { get { octaState.octaKeys } set { octaState.octaKeys = newValue } }
    var octaModeKeys: [NSButton] { get { octaState.octaModeKeys } set { octaState.octaModeKeys = newValue } }
    var octaSubtitle: NSTextField { octaState.octaSubtitle }
    var spaceKeyMonitor: Any? { get { octaState.spaceKeyMonitor } set { octaState.spaceKeyMonitor = newValue } }
    var octaMonoChannels: Set<Int>? { get { octaState.octaMonoChannels } set { octaState.octaMonoChannels = newValue } }
    var octaMIDIConnected: Bool { get { octaState.octaMIDIConnected } set { octaState.octaMIDIConnected = newValue } }
    var octaMIDIKeys: [NSButton] { get { octaState.octaMIDIKeys } set { octaState.octaMIDIKeys = newValue } }
    var octaTrackKeys: [NSButton] { get { octaState.octaTrackKeys } set { octaState.octaTrackKeys = newValue } }
    var octaMIDILabel: NSTextField { octaState.octaMIDILabel }
    var octaRightChannelLabel: NSTextField { octaState.octaRightChannelLabel }
    var octaTabKeys: [NSButton] { get { octaState.octaTabKeys } set { octaState.octaTabKeys = newValue } }
    var octaSidetrackKey: NSButton? { get { octaState.octaSidetrackKey } set { octaState.octaSidetrackKey = newValue } }
    var octaPage: Int { get { octaState.octaPage } set { octaState.octaPage = newValue } }
    var octaSampler: OctaSamplerWorkspace? { get { octaState.octaSampler } set { octaState.octaSampler = newValue } }
    var octaRemote: OctaRemoteSurface? { get { octaState.octaRemote } set { octaState.octaRemote = newValue } }
    var octaMIDITracks: Set<Int> { get { octaState.octaMIDITracks } set { octaState.octaMIDITracks = newValue } }
    /// Index into `choices` for the Octatrack, remembered across unplugs; Main Out stereo until the user picks.
    var savedOctaChoice: Int { monitorDefaults.object(forKey: "octaChoice") as? Int ?? 24 }
    var octaShowsMIDI: Bool { octaPage == 1 }
    /// Track 8 / Cue settings, mode, MIDI, track and page keys under the shared controls.
    func buildOctaSettings(in view: NSView) {
        track8Mode.selectedSegment = monitorDefaults.bool(forKey: "octaTrack8Master") ? 1 : 0
        cueMode.selectedSegment = monitorDefaults.bool(forKey: "octaCueStudio") ? 1 : 0
        for (title, control, ypos) in [("Track 8", track8Mode, CGFloat(411)), ("Cue", cueMode, CGFloat(379))] {
            let settingLabel = title == "Track 8" ? track8Label : cueLabel
            settingLabel.frame = NSRect(x: 24, y: ypos + 3, width: 180, height: 22)
            control.frame = NSRect(x: 394, y: ypos, width: 190, height: 26)
            control.target = self; control.action = #selector(octaConfigChanged)
            view.addSubview(settingLabel)
        }
        buildOctaModeKeys(in: view)
        buildOctaMIDIKeys(in: view)
        buildOctaTrackKeys(in: view)
        buildOctaTabs(in: view)
        buildOctaSidetrackKey(in: view)
    }
    /// Octatrack: follows OctaBAM plug / unplug. Losing it stops the monitor (Auto CUE resumes on return); saved routing stays.
    func octaBAMDevicesChanged() {
        let found = OctaBAMDetector.current()
        guard found != octaBAM else { return }
        if found == nil, lane != nil {
            desiredListening = false
            lane?.stop(); lane = nil; button.title = "CUE"; button.state = .off; button.contentTintColor = nil
        }
        reload()
        keepCueOn()
    }
    @objc func octaConfigChanged() {
        monitorDefaults.set(track8Mode.selectedSegment == 1, forKey: "octaTrack8Master")
        monitorDefaults.set(cueMode.selectedSegment == 1, forKey: "octaCueStudio")
        renderChannels(selected: selectedPair)
        updateOctaModeKeys()
        status.stringValue = "Match these modes to your Octatrack settings. Audio routing stays the same."
    }
    /// Colours the square track keys and the routing-row labels from the routing and MIDI track state.
    func updateOctaPairLabels() {
        let single = octaMonoChannels == nil && choices.indices.contains(selectedPair) ? choices[selectedPair] : nil
        let monitored = octaMonitoredChannels(single: single, channels: octaMonoChannels)
        for (pair, label) in pairLabels.enumerated() where choices.indices.contains(pair * 3) {
            let track = pair < 8
            let light = octaTrackLight(pair: pair, monitored: monitored, assigned: octaAudioAssigned(choices[pair * 3]) || (track && octaMIDIConnected),
                                       midiSelected: track && octaMIDITracks.contains(pair))
            setOctaLabelLight(label, light)
            if octaTrackKeys.indices.contains(pair) { setOctaChannelLight(octaTrackKeys[pair], light) }
        }
    }
    /// The key's channels are in the connected Octatrack's USB audio stream (the unplugged placeholder layout counts as none).
    func octaAudioAssigned(_ choice: ChannelChoice) -> Bool {
        selectedDevice != nil && octaChannels(choice).allSatisfy { $0 < channelCount }
    }
    /// Octatrack: a single choice, or every key whose channels are all Shift-picked (a pair lights when both its channels are).
    func isOctaSelected(choice: Int) -> Bool {
        guard let channels = octaMonoChannels else { return choice == selectedPair }
        return choices.indices.contains(choice) && octaChannels(choices[choice]).isSubset(of: channels)
    }
    /// Shift-click: adds or removes one mono channel, or both channels of a pair; the others keep playing as separate signals.
    func toggleMono(choice: Int) {
        let single = octaMonoChannels == nil && choices.indices.contains(selectedPair) ? choices[selectedPair] : nil
        setOctaChannels(toggleOctaMono(current: octaMonoChannels, single: single, choice: choices[choice]))
    }
    /// Plays exactly `channels` as separate mono signals; one channel becomes that mono key's single choice, none = silence.
    func setOctaChannels(_ channels: Set<Int>) {
        if channels.count == 1, let only = choices.firstIndex(where: { $0.mono && channels.contains($0.index) }) { return select(choice: only) }
        octaMonoChannels = channels
        updateSelection()
        applySelection()
        status.stringValue = channels.isEmpty ? "Nothing selected. Click a pair or channel to play it." : "\(lane == nil ? "Selected" : "Playing"): \(selectionName)"
    }
}
