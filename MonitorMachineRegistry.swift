import Foundation

/// A command-line tool a machine offers (`--render-rytm <folder>`, `--keyboard-reference`, ...).
struct MachineCommand {
    /// The flag that selects it, e.g. `--render-rytm`.
    let flag: String
    /// How many arguments must follow the flag.
    let argumentCount: Int
    /// Runs the tool with exactly `argumentCount` arguments.
    let run: ([String]) -> Void
}

/// What one machine (Octatrack, Rytm + Sidecar, Deluge) adds to the shared app: its self-tests and tools.
struct MonitorMachineEntry {
    /// Sort key so the self-test output keeps a stable order.
    let order: Int
    /// Runs the machine's self-tests; prints PASS lines, stops on the first failure.
    let selfTest: () -> Void
    let commands: [MachineCommand]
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
