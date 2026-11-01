import Cocoa

/// Where the monitor runs: its own menu-bar app, or inside a plug-in host (Avocado Rytm VST3 / AU / Standalone).
/// The panels read these instead of `Bundle.main` and `UserDefaults.standard`, which inside a host would name the host.
enum MonitorHost {
    /// True inside a plug-in: Auto CUE is never forced on, the host owns the window.
    static var isPlugin = false
    /// Bundle that carries `Fonts/`: the app bundle, or the plug-in bundle the Swift library lives in.
    static var resourceBundle: Bundle = .main
    /// Mirror of every channel-voice message sent to the Rytm (notes, CC, NRPN; never SysEx or realtime) for a host's MIDI out.
    /// While the USB port is absent the mirror carries them alone.
    static var midiOut: (([UInt8]) -> Void)?
    /// The monitor's settings: the app's own domain, or `local.monitor.rytm` when the panel runs inside a plug-in, so the
    /// plug-in and Rytm.app share one set of preferences and nothing lands in the host's defaults.
    static var defaults: UserDefaults = .standard
}

/// Shorthand for `MonitorHost.defaults` (a stored global `var` of this type crashes the Swift 6.4 optimizer's SIL verifier).
var monitorDefaults: UserDefaults { MonitorHost.defaults }
