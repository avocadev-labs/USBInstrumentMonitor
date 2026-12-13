import Cocoa
import AVFoundation
import CoreMIDI

/// Rytm (and its Sidecar view) state and hooks behind the shared `LaneControls` panel (docs/PLAN.md 1c).
final class RytmLaneState: LaneMachine {
    unowned let lane: LaneControls
    /// the MIXER view, made on first use and kept so its mix survives view switches.
    var mixer: RytmMixerPanel?
    /// shared sysex/CC link that keeps the machine's mute state current for the buttons and the mixer.
    var rytmLink: RytmMixerLink?
    var rytmRecord = RytmRecordMode.off
    var rytmPads: [RytmPad] = []
    let rytmMonitorLabel = NSTextField(labelWithString: "MONITOR")
    /// the open internal view (PADS / RECORDER / MIXER), its header keys and the RECORDER view (made on first use).
    var rytmView = RytmView.pads
    /// PADS view PLAY | MUTE | CHRO | SCNE | PERF mode and the SCNE / PERF inspector (RytmMacroViews.swift).
    let rytmPadModes = RytmPadsState()
    /// keyboard control (RytmKeyboardHost.swift, RYTM_KEYBOARD.md).
    var rytmKeyboard: RytmKeyboardController?
    var rytmViewKeys: [NSButton] = []
    var rytmRecorder: RytmRecorderPanel?
    /// RYTM › SAMPLER (track sound editor), made on first use.
    var rytmSampler: RytmSamplerWorkspace?
    /// RYTM › SDCR (Sidecar status), made on first use.
    var rytmSidecar: SidecarPanel?
    /// Rytm sampler MON (INPUT MONITOR) and sampler SRC keys in the Monitor column.
    var rytmInputMonitorKey: NSButton?
    var rytmSourceKey: NSButton?
    /// CLOCK / TRANSPORT / MONITOR / APP captions over the Rytm panel's shared controls.
    var rytmSectionLabels: [NSTextField] = []
    /// connection phase (OFFLINE → … → ONLINE), the virtual screen and the frame timer of the boot / power-off.
    var rytmPower = RytmConnectionTracker()
    let rytmDisplay = RytmDisplayView()
    /// GREY | BLACK under the Rytm panel title.
    let rytmFinishSwitch = RytmFinishSwitch(frame: .zero)
    /// SETTINGS → PERFORMANCE: the ECO | BALANCED | FULL keys, their captions and the title leaf (RytmPerformanceSwitch.swift).
    let rytmPerformanceSwitch = RytmPerformanceSwitch(frame: .zero)
    let rytmSettingsLabel = NSTextField(labelWithString: ""), rytmPerformanceLabel = NSTextField(labelWithString: "")
    let rytmEcoLeaf = RytmEcoLeafView(frame: .zero)
    var rytmPerformanceObserver: NSObjectProtocol?
    var rytmScreenStatus = RytmScreenStatus()
    /// Boot / power-off frames, paced by the performance mode's animation rate; nil outside the two animated phases.
    var rytmAnimator: RytmUITicker?
    /// How far the boot had got when the connection was lost, so the power-off fades the pads from what they showed.
    var rytmBootTimeAtLoss: Double?
    init(lane: LaneControls) { self.lane = lane }

    func adoptLook(in view: NSView) {
        lane.adoptRytmLook(in: view)
        let link = RytmMixerLink()
        link.changed = { [weak lane] in lane?.showRytmMutes(); lane?.mixer?.linkChanged() }
        link.noteReceived = { [weak lane] channel in lane?.rytmNoteReceived(channel: channel) }
        link.statusChanged = { [weak lane] text in lane?.showRytmLinkStatus(text) }
        link.machineTrackChanged = { [weak lane] track in lane?.rytmMachineTrackChanged(track) }
        link.startPolling()
        rytmLink = link
        rytmKeyboard = RytmKeyboardController(owner: lane, view: view)
    }
    func layout() { lane.layoutRytm() }
    var unplugged: (channels: Int, selection: Int, status: String) {
        (12, lane.selectedPair, "Connect Rytm and enable USB AUDIO/MIDI, then refresh.")
    }
    var savedChoice: Int { 0 }
    func connectedStatus(channelCount: Int) -> String { "Drum voices: mono. Main Out: stereo mix." }
    func renderChannelKeys() { lane.renderRytmPads() }
    func selectionChanged() { lane.showRytmMutes() }
    func transportPressed(tag: Int) -> Bool {
        lane.rytmTransportPressed(tag: tag, recordHeld: NSEvent.modifierFlags.contains(.option))
        return true
    }
    func showTransport(_ state: TransportState, hasOutput: Bool) {
        lane.updateRytmPower(present: hasOutput, state: state)
        lane.updateRytmTransport(state: state, present: hasOutput)
    }
    func autoCueChanged() { lane.rytmAutoCueChanged() }
    func listeningStarted() { mixer?.applyComputerMix() }
    var markBadge: MarkBadge? {
        let sidecar = SidecarWatch.shared
        let dot = sidecar.dot
        return MarkBadge(key: "\(dot)", note: sidecar.tooltipText) { sidecarDotted($0, dot) }
    }
}

/// Keeps the panel code's `mixer`-style names working on the Rytm state object.
extension LaneControls {
    // Safe: only this machine's files reach these names, and they run only on lanes whose machine is a RytmLaneState (makeLane builds it).
    private var rytmState: RytmLaneState { machine as! RytmLaneState }
    var mixer: RytmMixerPanel? { get { rytmState.mixer } set { rytmState.mixer = newValue } }
    var rytmLink: RytmMixerLink? { get { rytmState.rytmLink } set { rytmState.rytmLink = newValue } }
    var rytmRecord: RytmRecordMode { get { rytmState.rytmRecord } set { rytmState.rytmRecord = newValue } }
    var rytmPads: [RytmPad] { get { rytmState.rytmPads } set { rytmState.rytmPads = newValue } }
    var rytmMonitorLabel: NSTextField { rytmState.rytmMonitorLabel }
    var rytmView: RytmView { get { rytmState.rytmView } set { rytmState.rytmView = newValue } }
    var rytmPadModes: RytmPadsState { rytmState.rytmPadModes }
    var rytmKeyboard: RytmKeyboardController? { get { rytmState.rytmKeyboard } set { rytmState.rytmKeyboard = newValue } }
    var rytmViewKeys: [NSButton] { get { rytmState.rytmViewKeys } set { rytmState.rytmViewKeys = newValue } }
    var rytmRecorder: RytmRecorderPanel? { get { rytmState.rytmRecorder } set { rytmState.rytmRecorder = newValue } }
    var rytmSampler: RytmSamplerWorkspace? { get { rytmState.rytmSampler } set { rytmState.rytmSampler = newValue } }
    var rytmSidecar: SidecarPanel? { get { rytmState.rytmSidecar } set { rytmState.rytmSidecar = newValue } }
    var rytmInputMonitorKey: NSButton? { get { rytmState.rytmInputMonitorKey } set { rytmState.rytmInputMonitorKey = newValue } }
    var rytmSourceKey: NSButton? { get { rytmState.rytmSourceKey } set { rytmState.rytmSourceKey = newValue } }
    var rytmSectionLabels: [NSTextField] { get { rytmState.rytmSectionLabels } set { rytmState.rytmSectionLabels = newValue } }
    var rytmPower: RytmConnectionTracker { get { rytmState.rytmPower } set { rytmState.rytmPower = newValue } }
    var rytmDisplay: RytmDisplayView { rytmState.rytmDisplay }
    var rytmFinishSwitch: RytmFinishSwitch { rytmState.rytmFinishSwitch }
    var rytmPerformanceSwitch: RytmPerformanceSwitch { rytmState.rytmPerformanceSwitch }
    var rytmSettingsLabel: NSTextField { rytmState.rytmSettingsLabel }
    var rytmPerformanceLabel: NSTextField { rytmState.rytmPerformanceLabel }
    var rytmEcoLeaf: RytmEcoLeafView { rytmState.rytmEcoLeaf }
    var rytmPerformanceObserver: NSObjectProtocol? { get { rytmState.rytmPerformanceObserver } set { rytmState.rytmPerformanceObserver = newValue } }
    var rytmScreenStatus: RytmScreenStatus { get { rytmState.rytmScreenStatus } set { rytmState.rytmScreenStatus = newValue } }
    var rytmAnimator: RytmUITicker? { get { rytmState.rytmAnimator } set { rytmState.rytmAnimator = newValue } }
    var rytmBootTimeAtLoss: Double? { get { rytmState.rytmBootTimeAtLoss } set { rytmState.rytmBootTimeAtLoss = newValue } }
    @objc func openMixer() { showRytmView(.mixer) }
}
