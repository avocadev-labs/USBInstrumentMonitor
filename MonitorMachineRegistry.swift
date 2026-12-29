import Cocoa
import AVFoundation
import CoreMIDI

/// A command-line tool a machine offers (`--render-rytm <folder>`, `--keyboard-reference`, ...).
struct MachineCommand {
    /// The flag that selects it, e.g. `--render-rytm`.
    let flag: String
    /// How many arguments must follow the flag.
    let argumentCount: Int
    /// Runs the tool with exactly `argumentCount` arguments.
    let run: ([String]) -> Void
}

/// What a plain left-click on a machine's menu-bar logo does.
struct PrimaryClick {
    /// Tooltip wording, e.g. "click for Remote".
    let hint: String
    let run: (Monitor) -> Void
}

/// What one machine (Octatrack, Rytm + Sidecar, Deluge) adds to the shared app: its self-tests and tools.
struct MonitorMachineEntry {
    /// Sort key so the self-test output keeps a stable order.
    let order: Int
    /// Runs the machine's self-tests; prints PASS lines, stops on the first failure.
    let selfTest: () -> Void
    let commands: [MachineCommand]
    /// The `MonitorMachines` key this entry serves ("octa", "rytm", "deluge"); empty = no panel.
    var machine = ""
    /// Makes the machine's state object for its `LaneControls` panel.
    var makeLane: ((LaneControls) -> LaneMachine)?
    /// Menu-bar item name ("DLG"); items are ordered by it.
    var shortName = ""
    /// Panel title and tooltip name ("Analog Rytm MKII").
    var title = ""
    /// Hardware key in the Avocado Live Loader catalog (right-click "Max for Live" submenu); nil = none.
    var liveHardware: String?
    /// The machine's USB devices; plugging one in opens the app (`OpenOnConnect`). Empty = never opened that way.
    var usbDevices: [USBDeviceID] = []
    /// Own menu-bar logo; nil = the round `MachineBadge` knob.
    var logo: (() -> NSImage)?
    /// Styles the Refresh / Quit keys; nil = the Elektron function key.
    var styleFooterKeys: (([NSButton]) -> Void)?
    /// Extra right-click menu items; their target is the `Monitor` passed in.
    var menuItems: ((Monitor) -> [NSMenuItem])?
    /// Plain left-click on the menu-bar logo; nil = listen/stop, or the channels panel when unplugged.
    var primaryClick: PrimaryClick?
    /// Launch hooks with this machine's panels: before the first device reload, after it, and once the app is running.
    var willLoad: (([LaneControls]) -> Void)?
    var didLoad: (([LaneControls]) -> Void)?
    var didStart: (([LaneControls]) -> Void)?
}

/// A status badge a machine adds to its menu-bar mark (the Rytm's Sidecar dot).
struct MarkBadge {
    /// Changes whenever the drawn badge changes, so an equal key skips the redraw.
    let key: String
    /// Tooltip addition; nil = none.
    let note: String?
    /// Draws the badge onto the mark.
    let decorate: (NSImage) -> NSImage
}

/// One machine's state and behaviour inside the shared `LaneControls` panel. Core calls these hooks
/// at fixed points and never names a machine; each machine keeps its stored state in its own object.
protocol LaneMachine: AnyObject {
    /// MIDI ports for the transport/clock; nil = find the machine's port by name.
    var transportEndpoints: (source: () -> MIDIEndpointRef, destination: () -> MIDIEndpointRef)? { get }
    /// Applies the machine look and adds its own views, before the shared controls are added.
    func adoptLook(in view: NSView)
    /// Adds machine-only controls after the shared transport and clock controls.
    func buildControls(in view: NSView)
    /// Runs once the panel is fully built.
    func didFinishSetup()
    /// Lays out the whole panel.
    func layout()
    /// Re-reads machine-specific devices before the audio device is picked.
    func refreshDevices()
    /// Picks the machine's USB audio input.
    /// - Parameter devices: every audio capture device.
    /// - Parameter name: the machine key, matched against device names by default.
    /// - Returns: the device, or nil when not connected.
    func audioDevice(in devices: [AVCaptureDevice], name: String) -> AVCaptureDevice?
    /// Channel count, selection and status shown while the machine's audio is missing.
    var unplugged: (channels: Int, selection: Int, status: String) { get }
    /// The choice to select when a new device appears.
    var savedChoice: Int { get }
    /// Status line once the audio device is found.
    /// - Parameter channelCount: the device's channel count.
    /// - Returns: the text.
    func connectedStatus(channelCount: Int) -> String
    /// Removes machine-drawn channel keys before the channels are redrawn.
    func clearChannelKeys()
    /// Draws the machine's channel keys for the current `choices`.
    func renderChannelKeys()
    /// Refreshes machine keys after the selection changed.
    func selectionChanged()
    /// Machine-specific name of what is monitored; nil = the selected choice's name.
    var selectionName: String? { get }
    /// Called before a single choice becomes the selection.
    func willSelect(choice: Int)
    /// Custom mono mix to play instead of the selected pair; nil = the pair.
    var customMix: [(Int, Float, Float)]? { get }
    /// Called after the selection reached the audio lane.
    func selectionApplied()
    /// Handles a transport key itself; true = core sends nothing.
    func transportPressed(tag: Int) -> Bool
    /// Shows the transport state on the machine's keys.
    func showTransport(_ state: TransportState, hasOutput: Bool)
    /// Auto CUE was switched.
    func autoCueChanged()
    /// Periodic device check before Auto CUE decides.
    func pollDevices()
    /// The audio lane just started.
    func listeningStarted()
    /// Posted when the machine's MIDI port choice changes, so the transport re-finds its ports; nil = never.
    var transportRefresh: Notification.Name? { get }
    /// Called on every menu-bar mark tick (20 Hz).
    func markTick()
    /// Badge on the menu-bar mark; nil = none.
    var markBadge: MarkBadge? { get }
}

extension LaneMachine {
    var transportEndpoints: (source: () -> MIDIEndpointRef, destination: () -> MIDIEndpointRef)? { nil }
    func buildControls(in view: NSView) {}
    func didFinishSetup() {}
    func refreshDevices() {}
    func audioDevice(in devices: [AVCaptureDevice], name: String) -> AVCaptureDevice? {
        devices.first { $0.localizedName.lowercased().contains(name) }
    }
    func clearChannelKeys() {}
    func selectionChanged() {}
    var selectionName: String? { nil }
    func willSelect(choice: Int) {}
    var customMix: [(Int, Float, Float)]? { nil }
    func selectionApplied() {}
    func transportPressed(tag: Int) -> Bool { false }
    func autoCueChanged() {}
    func pollDevices() {}
    func listeningStarted() {}
    var transportRefresh: Notification.Name? { nil }
    func markTick() {}
    var markBadge: MarkBadge? { nil }
}

/// Base class each machine subclasses to register itself. Core finds the subclasses at run time,
/// so it never names a machine and each future repo links only its own machine.
class MonitorMachineRegistration: NSObject {
    /// The machine's entry; subclasses override.
    class var entry: MonitorMachineEntry { MonitorMachineEntry(order: .max, selfTest: {}, commands: []) }

    /// Every linked machine's entry, in `order`.
    static var all: [MonitorMachineEntry] {
        // Only this binary's own classes: walking every runtime class would touch system classes that break on retain.
        var count: UInt32 = 0
        guard let image = class_getImageName(MonitorMachineRegistration.self),
              let names = objc_copyClassNamesForImage(image, &count) else { return [] }
        defer { free(names) }
        return (0..<Int(count)).compactMap { index -> MonitorMachineEntry? in
            guard let registration = objc_getClass(names[index]) as? MonitorMachineRegistration.Type,
                  registration != MonitorMachineRegistration.self else { return nil }
            return registration.entry
        }.sorted { $0.order < $1.order }
    }

    /// The linked entry serving a `MonitorMachines` key.
    /// - Parameter machine: the key, e.g. "octa".
    /// - Returns: the entry, or nil when no linked machine serves it.
    static func entry(for machine: String) -> MonitorMachineEntry? {
        all.first { $0.machine == machine }
    }

    /// Makes the state object for a machine's panel.
    /// - Parameter machine: the `MonitorMachines` key.
    /// - Parameter lane: the panel that will own it.
    /// - Returns: the state, or nil when no linked machine serves that key.
    static func makeLane(for machine: String, lane: LaneControls) -> LaneMachine? {
        entry(for: machine)?.makeLane?(lane)
    }

    /// Finds the first registered command whose flag is on the command line with enough arguments after it.
    /// - Parameter arguments: the process arguments.
    /// - Returns: the command and its arguments, or nil when none matches.
    static func command(in arguments: [String]) -> (MachineCommand, [String])? {
        for command in all.flatMap(\.commands) {
            guard let index = arguments.firstIndex(of: command.flag), arguments.count > index + command.argumentCount else { continue }
            return (command, Array(arguments[(index + 1)..<(index + 1 + command.argumentCount)]))
        }
        return nil
    }
}
