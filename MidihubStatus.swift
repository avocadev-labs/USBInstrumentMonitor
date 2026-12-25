import AppKit
import CoreMIDI

/// What the menu bar shows about the Blokas Midihub: whether it is plugged in and how many USB ports the Mac sees.
struct MidihubPresence: Equatable {
    var inputs: Int
    var outputs: Int
    var connected: Bool { inputs + outputs > 0 }
}

/// Port-name markers. The Midihub registers as "Midihub MH-…"; DOREMIDI interfaces are separate cables, not hub ports.
enum MidihubNames {
    static let hub = "midihub"
    static let separate = ["doremidi"]
}

/// Counts the Midihub's MIDI ports from the Mac's endpoint names.
/// - Parameter sources: display names of every MIDI source (Mac inputs).
/// - Parameter destinations: display names of every MIDI destination (Mac outputs).
/// - Returns: the Midihub's port counts; zero ports = not connected.
func midihubPresence(sources: [String], destinations: [String]) -> MidihubPresence {
    let isHub = { (name: String) in name.lowercased().contains(MidihubNames.hub) }
    return MidihubPresence(inputs: sources.filter(isHub).count, outputs: destinations.filter(isHub).count)
}

/// Lists MIDI outputs that are separate interfaces (e.g. DOREMIDI) so the menu makes clear they bypass the hub.
/// - Parameter destinations: display names of every MIDI destination.
/// - Returns: the matching names, deduplicated, in their original order.
func separateMIDIInterfaces(destinations: [String]) -> [String] {
    var seen = Set<String>()
    return destinations.filter { name in
        MidihubNames.separate.contains { name.lowercased().contains($0) } && seen.insert(name).inserted
    }
}

/// A menu-bar mark that exists only while the Midihub is plugged in. Status only: it sends no MIDI.
final class MidihubMenuBarItem: NSObject, NSMenuDelegate {
    private var item: NSStatusItem?
    private var timer: Timer?
    private var presence = MidihubPresence(inputs: 0, outputs: 0)

    /// Starts polling the MIDI ports every 2 s (the app's existing device-check rhythm).
    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func endpointNames(count: Int, at endpoint: (Int) -> MIDIEndpointRef) -> [String] {
        (0..<count).compactMap { index in
            var value: Unmanaged<CFString>?
            guard MIDIObjectGetStringProperty(endpoint(index), kMIDIPropertyDisplayName, &value) == noErr else { return nil }
            return value?.takeRetainedValue() as String?
        }
    }

    private var destinationNames: [String] {
        endpointNames(count: MIDIGetNumberOfDestinations()) { MIDIGetDestination($0) }
    }

    private func refresh() {
        let sources = endpointNames(count: MIDIGetNumberOfSources()) { MIDIGetSource($0) }
        let now = midihubPresence(sources: sources, destinations: destinationNames)
        guard now != presence || (now.connected && item == nil) else { return }
        presence = now
        now.connected ? show() : hide()
    }

    private func show() {
        let status = item ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Keeps a Cmd-dragged position across unplug/replug, which recreates the item.
        status.autosaveName = "MidihubStatus"
        status.button?.image = midihubMark()
        status.button?.imagePosition = .imageOnly
        status.button?.toolTip = "Midihub connected · \(presence.inputs) in / \(presence.outputs) out"
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        item = status
    }

    private func hide() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    /// Rebuilt on every open, so a DOREMIDI plugged in while the hub stays connected still shows.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "● Midihub: connected", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "USB ports seen by the Mac: \(presence.inputs) in / \(presence.outputs) out", action: nil, keyEquivalent: "")
        let separate = separateMIDIInterfaces(destinations: destinationNames)
        if !separate.isEmpty {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Separate (not through the Midihub)", action: nil, keyEquivalent: "")
            separate.forEach { menu.addItem(withTitle: $0, action: nil, keyEquivalent: "") }
        }
        menu.addItem(.separator())
        let editor = NSMenuItem(title: "Open Midihub Editor…", action: #selector(openEditor), keyEquivalent: "")
        editor.target = self
        menu.addItem(editor)
    }

    @objc private func openEditor() {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-a", "Midihub Editor"]
        // Not installed (or renamed): fall back to the Blokas page instead of a silent no-op.
        // Never wait on the main thread: `open` reports a missing app through its exit status.
        open.terminationHandler = { [weak self] process in
            if process.terminationStatus != 0 { DispatchQueue.main.async { self?.openBlokasPage() } }
        }
        guard (try? open.run()) != nil else { return openBlokasPage() }
    }

    private func openBlokasPage() {
        if let url = URL(string: "https://blokas.io/midihub/") { NSWorkspace.shared.open(url) }
    }

    /// Framed "MHUB" letters as a template image, so it follows light/dark like the machine logos.
    private func midihubMark() -> NSImage {
        let text = NSAttributedString(string: "MHUB", attributes: [.font: NSFont.boldSystemFont(ofSize: 9)])
        let size = NSSize(width: text.size().width + 6, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.set()
            let frame = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 2.5, yRadius: 2.5)
            frame.lineWidth = 1.3
            frame.stroke()
            text.draw(at: NSPoint(x: 3, y: (rect.height - text.size().height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Self-test for the Midihub detection rules. Sends no MIDI.
/// - Returns: the PASS line.
func midihubStatusSelfTest() -> String {
    let none = midihubPresence(sources: ["DOREMiDi UMH-30"], destinations: ["DOREMiDi UMH-30"])
    precondition(!none.connected, "a DOREMIDI cable alone is not the Midihub")
    let hub = midihubPresence(sources: ["Midihub MH-04DM4S6 Port 1", "Midihub MH-04DM4S6 Port 2"],
                              destinations: ["MIDIHUB MH-04DM4S6 Port 1", "Analog Rytm MKII"])
    precondition(hub == MidihubPresence(inputs: 2, outputs: 1), "Midihub ports are counted, case-insensitive")
    let separate = separateMIDIInterfaces(destinations: ["DOREMiDi UMH-30", "Midihub MH-04DM4S6", "DOREMiDi UMH-30"])
    precondition(separate == ["DOREMiDi UMH-30"], "DOREMIDI listed once, the hub never")
    return "PASS: Midihub menu-bar mark: shown only while Midihub ports exist; DOREMIDI listed as separate"
}
