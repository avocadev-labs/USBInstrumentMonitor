import Cocoa
import AVFoundation
import CoreMIDI

/// Deluge state and hooks behind the shared `LaneControls` panel (docs/PLAN.md 1c).
final class DelugeLaneState: LaneMachine {
    unowned let lane: LaneControls
    var delugeLink: DelugeSongLink?
    /// Deluge-only views and the last song report.
    var delugeChrome: DelugeChrome?
    /// KIT section and SYNTH page; both play the clip selected on the Deluge via MIDI Follow.
    var delugeKit: DelugeKitSection?
    var delugeSynth: DelugeSynthPage?
    var delugeParams: DelugeParamsWindowController?
    var delugePreset: DelugePresetWindowController?
    var delugeCommands: DelugeCommandsSection?
    init(lane: LaneControls) { self.lane = lane }

    func adoptLook(in view: NSView) {
        lane.adoptDelugeLook(in: view)
        let link = DelugeSongLink()
        link.changed = { [weak lane] state in lane?.delugeSongChanged(state) }
        delugeLink = link
        lane.installDelugeInstrument(in: view)
    }
    func didFinishSetup() { delugeLink?.start() }
    func layout() { lane.layoutDeluge() }
    func markTick() { lane.updateDelugeSignals() }
    var unplugged: (channels: Int, selection: Int, status: String) {
        (8, lane.savedDelugeChoice, "Device not connected. Connect by USB, then refresh.")
    }
    var savedChoice: Int { lane.savedDelugeChoice }
    func connectedStatus(channelCount: Int) -> String { "Choose a channel, then CUE — or press Play on the machine." }
    func renderChannelKeys() { lane.renderDelugePads() }
    func selectionApplied() { lane.rememberDelugeChoice() }
    func showTransport(_ state: TransportState, hasOutput: Bool) {
        setOctaLit(lane.transportPlay, transportLights(playing: state.playing).play)
        delugeSynth?.showTransport(playing: state.playing, sent: state.sent)
    }
}

/// Keeps the panel code's `delugeLink`-style names working on the Deluge state object.
extension LaneControls {
    // Safe: only this machine's files reach these names, and they run only on lanes whose machine is a DelugeLaneState (makeLane builds it).
    private var delugeState: DelugeLaneState { machine as! DelugeLaneState }
    var delugeLink: DelugeSongLink? { get { delugeState.delugeLink } set { delugeState.delugeLink = newValue } }
    var delugeChrome: DelugeChrome? { get { delugeState.delugeChrome } set { delugeState.delugeChrome = newValue } }
    var delugeKit: DelugeKitSection? { get { delugeState.delugeKit } set { delugeState.delugeKit = newValue } }
    var delugeSynth: DelugeSynthPage? { get { delugeState.delugeSynth } set { delugeState.delugeSynth = newValue } }
    var delugeParams: DelugeParamsWindowController? { get { delugeState.delugeParams } set { delugeState.delugeParams = newValue } }
    var delugePreset: DelugePresetWindowController? { get { delugeState.delugePreset } set { delugeState.delugePreset = newValue } }
    var delugeCommands: DelugeCommandsSection? { get { delugeState.delugeCommands } set { delugeState.delugeCommands = newValue } }
}
