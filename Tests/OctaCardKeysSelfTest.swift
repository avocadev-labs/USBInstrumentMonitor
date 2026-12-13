import Cocoa

/// Card copy / folder removal on a throw-away set, then the card window's keys driven offscreen against that set (read-only).
/// Never touches the real card or mirror.
/// - Returns: the PASS line.
func octaCardKeysSelfTest() -> String {
    // -O drops precondition messages; name the failed check before trapping.
    func check(_ condition: Bool, _ message: String = "") {
        guard !condition else { return }
        print("FAIL: Octatrack Card keys: \(message)"); fflush(stdout)
        preconditionFailure(message)
    }
    let fileManager = FileManager.default
    let base = fileManager.temporaryDirectory.appendingPathComponent("octa-card-keys-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: base) }
    let card = base.appendingPathComponent("card/SET"), mirror = base.appendingPathComponent("mirror/SET")
    var wav = Data("RIFF".utf8) + Data([0, 0, 0, 0]) + Data("WAVEfmt ".utf8) + Data([16, 0, 0, 0, 1, 0, 1, 0])
    wav += Data([0x44, 0xAC, 0, 0]) + Data([0, 0, 0, 0, 2, 0, 16, 0]) + Data("data".utf8) + Data([4, 0, 0, 0, 0, 0, 0, 0])
    let project = Data("[SAMPLE]\nTYPE=FLEX\nSLOT=1\nPATH=../AUDIO/LOOPS/128_A.wav\n[/SAMPLE]\n".utf8)
    for root in [card, mirror] {
        for folder in ["AUDIO/LOOPS", "AUDIO/EMPTY", "P1"] {
            try! fileManager.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try! wav.write(to: root.appendingPathComponent("AUDIO/LOOPS/128_A.wav"))
        try! Data([1, 2, 3]).write(to: root.appendingPathComponent("AUDIO/LOOPS/128_A.ot"))
        try! project.write(to: root.appendingPathComponent("P1/project.work"))
    }
    let exists = { (url: URL, path: String) in fileManager.fileExists(atPath: url.appendingPathComponent(path).path) }

    let store = OctaCardStore(setRoot: card, mirrorSet: mirror, isCard: true)
    let sample = store.scan().samples.first { $0.path == "AUDIO/LOOPS/128_A.wav" }!
    check(sample.usedBy == ["P1 FLEX 1"], "fixture slot found")
    check(try! store.copy(sample, to: "AUDIO") == "AUDIO/128_A.wav")
    check([card, mirror].allSatisfy { exists($0, "AUDIO/128_A.wav") && exists($0, "AUDIO/128_A.ot") }, "copy + .ot on card and mirror")
    check((try? Data(contentsOf: card.appendingPathComponent("P1/project.work"))) == project, "copy leaves project slots alone")
    check((try? store.copy(sample, to: "AUDIO")) == nil, "existing name refused")
    check((try? store.copy(sample, to: "P1")) == nil, "project folders refused")
    check((try? store.removeFolder("AUDIO/LOOPS")) == nil && exists(card, "AUDIO/LOOPS/128_A.wav"), "non-empty folder kept")
    check((try? store.removeFolder("AUDIO")) == nil && (try? store.removeFolder("P1")) == nil, "AUDIO and projects kept")
    try! Data().write(to: card.appendingPathComponent("AUDIO/EMPTY/._sidecar"))
    _ = try! store.removeFolder("AUDIO/EMPTY")
    check(!exists(card, "AUDIO/EMPTY") && !exists(mirror, "AUDIO/EMPTY"), "empty folder (sidecars only) removed on card and mirror")
    let readOnly = OctaCardStore(setRoot: card, mirrorSet: mirror, isCard: false)
    check((try? readOnly.copy(sample, to: "AUDIO/LOOPS")) == nil && (try? readOnly.removeFolder("AUDIO/LOOPS")) == nil, "read-only refuses")

    _ = NSApplication.shared
    let controller = OctaCardWindowController()
    controller.customSetRoot = card.standardizedFileURL
    controller.reload(resetStore: true)
    let loaded = Date(timeIntervalSinceNow: 10)
    while !controller.folders.contains("AUDIO/LOOPS"), Date() < loaded { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    check(!controller.store.isCard && controller.folders == ["AUDIO", "AUDIO/LOOPS", "P1"], "⌘O folder browsed read-only")
    let window = controller.window as! OctaCardKeyWindow
    let press = { (keyCode: UInt16, flags: NSEvent.ModifierFlags) in
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    }
    window.makeFirstResponder(controller.folderTable)
    check(!window.performKeyEquivalent(with: press(45, .command)), "⌘N disabled on a read-only set")
    check(window.performKeyEquivalent(with: press(15, .command)), "⌘R rescans")
    check(controller.windowWillReturnUndoManager(window) === controller.fileUndo, "lists undo card changes")
    check(window.performKeyEquivalent(with: press(3, .command)) && window.firstResponder is NSText, "⌘F focuses the filter")
    check(!window.performKeyEquivalent(with: press(15, .command)), "no file shortcut while typing")
    check(controller.windowWillReturnUndoManager(window) === controller.textUndo, "⌘Z in the filter only undoes typing")
    window.makeFirstResponder(controller.folderTable)
    while !controller.folders.contains("AUDIO/LOOPS"), Date() < loaded { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    controller.folderTable.selectRowIndexes([1], byExtendingSelection: false)
    controller.folderTable.keyDown(with: press(123, .function))
    check(controller.selectedFolder == "AUDIO", "← selects the parent folder")
    controller.folderTable.keyDown(with: press(36, []))
    check(window.firstResponder === controller.sampleTable && controller.selected.map(\.name) == ["128_A.wav"], "Return opens the folder")
    window.makeFirstResponder(controller.folderTable)
    controller.folderTable.selectRowIndexes([1], byExtendingSelection: false)
    check(window.performKeyEquivalent(with: press(0, .command)) && controller.selected.count == controller.shown.count
                 && controller.shown.count == 1 && window.firstResponder === controller.sampleTable, "⌘A in the folders selects every sample")
    controller.sampleTable.keyDown(with: press(123, .function))
    check(window.firstResponder === controller.folderTable, "← returns to the folders")
    // Resolved, not run: running ⌘C would overwrite the user's clipboard.
    check(window.commandTarget(for: #selector(NSText.copy(_:)), explicit: nil) === controller, "⌘C in a list copies files")
    check(window.commandTarget(for: Selector(("undo:")), explicit: nil) === window, "⌘Z in a list goes to the window's file undo")
    window.makeFirstResponder(controller.search)
    check(window.commandTarget(for: #selector(NSText.paste(_:)), explicit: nil) is NSText, "⌘V while typing pastes text")
    window.close()
    return "PASS: Octatrack Card keys: copy/.ot/mirror, empty-folder removal, read-only + typing disable ⌘ keys, ←/Return/⌘A navigation, ⌘C/⌘V/⌘Z targets"
}

/// Registers this self-test from Tests/ so builds without Tests/ (the AvocadoRytm plug-in) never name it.
final class OctaCardKeysSelfTestRegistration: MonitorMachineRegistration {
    override class var entry: MonitorMachineEntry {
        MonitorMachineEntry(order: 5, selfTest: { print(octaCardKeysSelfTest()) }, commands: [])
    }
}
