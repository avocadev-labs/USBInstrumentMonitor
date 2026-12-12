import Cocoa

// Octatrack Card shortcuts: one table drives the window's ⌘ keys, the lists' right-click menu and the key tooltips.

/// One shortcut of the card window.
struct OctaCardCommand {
    var title: String
    var action: Selector
    /// Shown in the menu. Matching uses `keyCode` (QWERTY position), so ⌘ keys also work on the Hebrew layout.
    var keyEquivalent: String
    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags
    /// Standard editing actions go to the first responder: the search field's editor while typing, else the window controller.
    var viaResponderChain = false

    /// "⇧⌘R"-style label, in the menu's modifier order.
    var shortcutLabel: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let key: String
        switch keyEquivalent {
        case " ": key = "Space"
        case "\u{8}": key = "Delete"
        default: key = keyEquivalent.uppercased()
        }
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + key
    }
}

/// Menu sections, in order; the menu puts a separator between them.
let octaCardCommandGroups: [[OctaCardCommand]] = [
    [.init(title: "Play / Stop", action: #selector(OctaCardWindowController.playClicked), keyEquivalent: " ", keyCode: 49, modifiers: [])],
    [.init(title: "Open Card or Folder…", action: #selector(OctaCardWindowController.openSetClicked), keyEquivalent: "o", keyCode: 31, modifiers: .command),
     .init(title: "Rescan Card", action: #selector(OctaCardWindowController.rescanClicked), keyEquivalent: "r", keyCode: 15, modifiers: .command),
     .init(title: "Filter", action: #selector(OctaCardWindowController.focusSearch), keyEquivalent: "f", keyCode: 3, modifiers: .command)],
    [.init(title: "Add Audio Files…", action: #selector(OctaCardWindowController.addClicked), keyEquivalent: "a", keyCode: 0, modifiers: [.command, .shift]),
     .init(title: "New Folder…", action: #selector(OctaCardWindowController.newFolderClicked), keyEquivalent: "n", keyCode: 45, modifiers: .command),
     .init(title: "Rename…", action: #selector(OctaCardWindowController.renameClicked), keyEquivalent: "r", keyCode: 15, modifiers: [.command, .shift]),
     .init(title: "Delete…", action: #selector(OctaCardWindowController.deleteClicked), keyEquivalent: "\u{8}", keyCode: 51, modifiers: .command)],
    [.init(title: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a", keyCode: 0, modifiers: .command, viaResponderChain: true),
     .init(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c", keyCode: 8, modifiers: .command, viaResponderChain: true),
     .init(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v", keyCode: 9, modifiers: .command, viaResponderChain: true)],
    [.init(title: "Reveal in Finder", action: #selector(OctaCardWindowController.revealClicked), keyEquivalent: "f", keyCode: 3, modifiers: [.command, .shift]),
     .init(title: "Show Info", action: #selector(OctaCardWindowController.infoClicked), keyEquivalent: "i", keyCode: 34, modifiers: .command)],
    [.init(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z", keyCode: 6, modifiers: .command, viaResponderChain: true),
     .init(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z", keyCode: 6, modifiers: [.command, .shift], viaResponderChain: true)],
]

/// The command a key press triggers: same key code and exactly the same ⌃⌥⇧⌘ modifiers.
/// - Parameters:
///   - keyCode: the event's hardware key code.
///   - modifiers: the event's modifier flags; others (caps lock, fn) are ignored.
/// - Returns: the matching command, or nil.
func octaCardCommand(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> OctaCardCommand? {
    let pressed = modifiers.intersection([.control, .option, .shift, .command])
    return octaCardCommandGroups.joined().first { $0.keyCode == keyCode && $0.modifiers == pressed }
}

/// Button tooltip: what the key does and its shortcut, from the command table.
/// - Parameters:
///   - text: the action in words.
///   - action: the button's selector; its shortcut is appended when the table has one.
func octaCardTooltip(_ text: String, _ action: Selector) -> String {
    octaCardCommandGroups.joined().first { $0.action == action }.map { "\(text) (\($0.shortcutLabel))" } ?? text
}

/// The lists' right-click menu. Items validate against the controller (read-only card, typing, selection).
/// - Parameter target: the window controller, for the card's own actions.
func makeOctaCardMenu(target: AnyObject) -> NSMenu {
    let menu = NSMenu(title: "Octatrack Card")
    for (index, group) in octaCardCommandGroups.enumerated() {
        if index > 0 { menu.addItem(.separator()) }
        for command in group {
            let item = NSMenuItem(title: command.title, action: command.action, keyEquivalent: command.keyEquivalent)
            item.keyEquivalentModifierMask = command.modifiers
            item.target = command.viaResponderChain ? nil : target
            menu.addItem(item)
        }
    }
    return menu
}

/// The card window. The app is a menu-bar accessory without a main menu, so ⌘ keys are matched here against the command
/// table; a disabled command (typing, read-only card, nothing selected) falls through to AppKit, so text fields keep ⌘A/⌘⌫.
final class OctaCardKeyWindow: NSWindow {
    var commandMenu: NSMenu?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command), let menu = commandMenu,
              let command = octaCardCommand(keyCode: event.keyCode, modifiers: event.modifierFlags),
              let item = menu.items.first(where: { $0.action == command.action && $0.keyEquivalentModifierMask == command.modifiers }),
              let target = commandTarget(for: command.action, explicit: item.target), isEnabled(item, for: target),
              NSApp.sendAction(command.action, to: target, from: item)
        else { return super.performKeyEquivalent(with: event) }
        return true
    }
    /// Who handles `action` in this window: the item's own target, else the first responder up the chain, else the delegate.
    /// Resolved here rather than through NSApp, which follows whichever window is key.
    func commandTarget(for action: Selector, explicit: AnyObject?) -> AnyObject? {
        if let explicit { return explicit }
        var responder = firstResponder
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        return (delegate as AnyObject?).flatMap { $0.responds(to: action) ? $0 : nil }
    }
    private func isEnabled(_ item: NSMenuItem, for target: AnyObject) -> Bool {
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
        return true
    }
}

/// Offline checks for the self-test.
/// - Returns: the PASS line.
func octaCardShortcutSelfTest() -> String {
    let commands = Array(octaCardCommandGroups.joined())
    let combos = commands.map { "\($0.keyCode)-\($0.modifiers.rawValue)" }
    precondition(Set(combos).count == commands.count, "no two card commands share a key")
    precondition(octaCardCommand(keyCode: 15, modifiers: .command)?.action == #selector(OctaCardWindowController.rescanClicked))
    precondition(octaCardCommand(keyCode: 15, modifiers: [.command, .shift])?.action == #selector(OctaCardWindowController.renameClicked))
    precondition(octaCardCommand(keyCode: 15, modifiers: [.command, .capsLock])?.action == #selector(OctaCardWindowController.rescanClicked), "caps lock ignored")
    precondition(octaCardCommand(keyCode: 15, modifiers: [.command, .option]) == nil, "extra modifier = no match")
    precondition(octaCardCommand(keyCode: 51, modifiers: .command)?.shortcutLabel == "⌘Delete")
    precondition(octaCardCommand(keyCode: 0, modifiers: [.command, .shift])?.shortcutLabel == "⇧⌘A")
    precondition(octaCardTooltip("Rescan", #selector(OctaCardWindowController.rescanClicked)) == "Rescan (⌘R)")
    precondition(octaCardTooltip("Move", #selector(OctaCardWindowController.moveClicked(_:))) == "Move", "no shortcut, no suffix")
    let menu = makeOctaCardMenu(target: NSObject())
    precondition(menu.items.filter { !$0.isSeparatorItem }.count == commands.count)
    return "PASS: Octatrack Card shortcuts: \(commands.count) unique keys, key-code matching, modifier labels, menu built from the table"
}
