import Foundation
import XPC

/// A USB device as launchd matches it: the numbers from its USB descriptor.
struct USBDeviceID: Hashable {
    let vendor: Int
    let product: Int
}

/// Opens the app when one of its machines is plugged in, instead of at every login.
/// Each app keeps one launch agent in `~/Library/LaunchAgents`; launchd starts the app's own binary with
/// `flag` when a matching USB device appears, and that short-lived process opens the app and exits.
enum OpenOnConnect {
    /// Command-line flag launchd passes when a machine was plugged in.
    static let flag = "--device-connected"
    /// Setting that switches the agent off (`defaults write <bundle id> openOnConnectOff -bool true`).
    static let disabledKey = "openOnConnectOff"
    private static let eventStream = "com.apple.iokit.matching"
    /// How long a `flag` launch waits for its USB event; started by hand, none comes.
    private static let eventTimeout: TimeInterval = 5

    /// The launchd label of an app's agent.
    /// - Parameter bundleID: the app's bundle identifier.
    /// - Returns: the label, also the plist's file name.
    static func agentLabel(bundleID: String) -> String { "\(bundleID).onconnect" }

    /// The launch agent that starts `executable` when one of `devices` appears on USB.
    /// - Parameter label: the launchd label.
    /// - Parameter executable: the app's binary inside its bundle.
    /// - Parameter devices: the USB devices to react to.
    /// - Returns: the property list launchd reads.
    static func agentPlist(label: String, executable: String, devices: [USBDeviceID]) -> [String: Any] {
        let matches = devices.map { device -> (String, Any) in
            (String(format: "usb-%04x-%04x", device.vendor, device.product),
             ["IOProviderClass": "IOUSBHostDevice", "idVendor": device.vendor, "idProduct": device.product,
              "IOMatchLaunchStream": true] as [String: Any])
        }
        return ["Label": label,
                "ProgramArguments": [executable, flag],
                "LimitLoadToSessionType": "Aqua",
                "LaunchEvents": [eventStream: Dictionary(matches) { first, _ in first }]]
    }

    /// Keeps this app's agent in step with its bundle path and machines; called once at launch.
    /// - Parameter machines: the `MonitorMachines` keys this bundle shows.
    static func register(machines: [String]) {
        guard !MonitorHost.isPlugin, Bundle.main.bundleURL.pathExtension == "app",
              let bundleID = Bundle.main.bundleIdentifier, let executable = Bundle.main.executablePath else { return }
        let devices = machines.flatMap { MonitorMachineRegistration.entry(for: $0)?.usbDevices ?? [] }
        let label = agentLabel(bundleID: bundleID)
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
        let wanted = devices.isEmpty || monitorDefaults.bool(forKey: disabledKey)
            ? nil : agentPlist(label: label, executable: executable, devices: devices)
        // launchctl can take a moment; the app must not wait for it.
        DispatchQueue.global(qos: .utility).async { apply(wanted, label: label, file: file) }
    }

    /// Writes or removes the agent file and tells launchd, only when the file or what launchd has loaded is off.
    private static func apply(_ wanted: [String: Any]?, label: String, file: URL) {
        let current = NSDictionary(contentsOf: file)
        let domain = "gui/\(getuid())"
        // An unchanged file is not enough: the first bootstrap may have failed, or the job was booted out by hand.
        let loaded = launchctl(["print", "\(domain)/\(label)"]) == 0
        let fileIsRight = wanted.map { current?.isEqual(to: $0) == true } ?? false
        if fileIsRight && loaded { return }
        if loaded { launchctl(["bootout", "\(domain)/\(label)"]) }
        guard let wanted else { try? FileManager.default.removeItem(at: file); return }
        if !fileIsRight {
            // A fresh account has no LaunchAgents folder yet.
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = try? PropertyListSerialization.data(fromPropertyList: wanted, format: .xml, options: 0),
                  (try? data.write(to: file, options: .atomic)) != nil else { return }
        }
        launchctl(["bootstrap", domain, file.path])
    }

    /// - Returns: launchctl's exit status, or nil when it could not start.
    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32? {
        run("/bin/launchctl", arguments)
    }

    /// - Returns: the tool's exit status, or nil when it could not start.
    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) -> Int32? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Body of a `flag` launch: takes the USB event from launchd, opens the app in the background and exits.
    /// The event must be taken, or launchd starts this again every few seconds while the machine stays plugged in.
    static func handleConnection() -> Never {
        xpc_set_event_stream_handler(eventStream, .main) { _ in
            run("/usr/bin/open", ["-g", Bundle.main.bundlePath])
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + eventTimeout) { exit(0) }
        dispatchMain()
    }
}

/// Self-test of the agent's shape; no file is written and launchd is not touched.
/// - Returns: the PASS line.
func openOnConnectSelfTest() -> String {
    let rytm = USBDeviceID(vendor: 0x1935, product: 0x0b48)
    let plist = OpenOnConnect.agentPlist(label: OpenOnConnect.agentLabel(bundleID: "local.monitor.rytm"),
                                         executable: "/Applications/Rytm.app/Contents/MacOS/Rytm", devices: [rytm, rytm])
    precondition(plist["Label"] as? String == "local.monitor.rytm.onconnect", "agent label")
    precondition(plist["ProgramArguments"] as? [String] == ["/Applications/Rytm.app/Contents/MacOS/Rytm", "--device-connected"],
                 "agent starts the app's own binary with the flag")
    precondition(plist["RunAtLoad"] == nil && plist["KeepAlive"] == nil, "never at login, never kept alive")
    let events = (plist["LaunchEvents"] as? [String: [String: [String: Any]]])?["com.apple.iokit.matching"]
    precondition(events?.count == 1, "one match per device, a repeated device once")
    let match = events?["usb-1935-0b48"]
    precondition(match?["idVendor"] as? Int == 0x1935 && match?["idProduct"] as? Int == 0x0b48, "USB numbers")
    precondition(match?["IOProviderClass"] as? String == "IOUSBHostDevice" && match?["IOMatchLaunchStream"] as? Bool == true,
                 "launchd starts the job on the USB match")
    let machines = MonitorMachineRegistration.all.filter { !$0.machine.isEmpty }
    for entry in machines {
        precondition(!entry.usbDevices.isEmpty, "\(entry.machine) has a USB device to open on")
        let agent = OpenOnConnect.agentPlist(label: entry.machine, executable: "/x", devices: entry.usbDevices)
        let matches = (agent["LaunchEvents"] as? [String: [String: Any]])?["com.apple.iokit.matching"]
        precondition(matches?.count == entry.usbDevices.count, "\(entry.machine): one match per USB device")
    }
    let claimed = machines.flatMap(\.usbDevices)
    precondition(Set(claimed).count == claimed.count, "no USB device is claimed by two machines")
    return "PASS: open on connect: one launch agent per app, started by its machines' USB devices only"
}
