import Cocoa
import AVFoundation
import CoreMedia
import AudioToolbox
import CoreMIDI
import CoreAudio

// Entry point of the monitor app (copied to main.swift by build.sh): command-line tools, the launch launchd makes when a
// machine is plugged in, the self-test, or the menu-bar app.
// Machine tools (--render-rytm, --render-deluge, ...) and self-tests register through MonitorMachineRegistration.
if let (command, arguments) = MonitorMachineRegistration.command(in: CommandLine.arguments) {
    command.run(arguments)
} else if CommandLine.arguments.contains(OpenOnConnect.flag) {
    OpenOnConnect.handleConnection()
} else if CommandLine.arguments.contains("--self-test") {
    monitorCoreSelfTest()
    MonitorMachineRegistration.all.forEach { $0.selfTest() }
} else {
    let app = NSApplication.shared
    let delegate = Monitor()
    app.delegate = delegate; app.setActivationPolicy(.accessory); app.run()
}
