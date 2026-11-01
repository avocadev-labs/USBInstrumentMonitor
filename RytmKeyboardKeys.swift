import Cocoa

/// Keyboard plumbing for the Rytm panel's keyboard control (RYTM_KEYBOARD.md): physical keys, modifiers and the one
/// normalised event every key press becomes. Key codes are physical (ANSI positions), so the map works with the Hebrew
/// input source too.

/// Modifier keys a shortcut needs. Caps Lock is not one: it is only an optional FUNC latch.
struct RytmKeyMods: OptionSet, Hashable, Codable {
    let rawValue: UInt8
    static let shift = RytmKeyMods(rawValue: 1)
    static let option = RytmKeyMods(rawValue: 2)
    static let command = RytmKeyMods(rawValue: 4)
    static let control = RytmKeyMods(rawValue: 8)

    /// - Parameter flags: AppKit modifier flags of an event.
    init(_ flags: NSEvent.ModifierFlags) {
        var mods: RytmKeyMods = []
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.control) { mods.insert(.control) }
        self = mods
    }
    init(rawValue: UInt8) { self.rawValue = rawValue }

    /// Mac notation, in the system's order (⌃⌥⇧⌘).
    var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

/// One physical key plus the modifiers held with it.
struct RytmKeyStroke: Hashable, Codable {
    let keyCode: UInt16
    var mods: RytmKeyMods = []

    /// e.g. "⇧Space", "⌥3", "F".
    var title: String { mods.symbols + rytmKeyName(keyCode) }
}

/// Physical key names (US ANSI legends) by virtual key code.
let rytmKeyNames: [UInt16: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E",
    15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-",
    28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'",
    40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`",
    51: "Delete", 53: "Esc", 57: "Caps Lock", 56: "Shift", 60: "Shift", 58: "Option", 61: "Option", 55: "Command",
    54: "Command", 59: "Control", 62: "Control", 63: "fn",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
    123: "←", 124: "→", 125: "↓", 126: "↑",
    65: "Num .", 67: "Num *", 69: "Num +", 71: "Num Clear", 75: "Num /", 76: "Num Enter", 78: "Num -", 81: "Num =",
    82: "Num 0", 83: "Num 1", 84: "Num 2", 85: "Num 3", 86: "Num 4", 87: "Num 5", 88: "Num 6", 89: "Num 7", 91: "Num 8", 92: "Num 9",
]

/// - Parameter keyCode: virtual key code.
/// - Returns: its legend, or "key N" for keys without one.
func rytmKeyName(_ keyCode: UInt16) -> String { rytmKeyNames[keyCode] ?? "key \(keyCode)" }

/// Key codes of the modifier keys themselves (they arrive as flagsChanged, never as key down / up).
let rytmModifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
let rytmShiftKeyCodes: Set<UInt16> = [56, 60]

/// One keyboard event, free of AppKit types so the engine is testable (KeyboardEventNormalizer).
struct RytmKeyInput: Equatable {
    enum Kind: Equatable { case down, up, flags }
    let kind: Kind
    let keyCode: UInt16
    let mods: RytmKeyMods
    /// Auto-repeat of a held key (keyboard repeat, not a new press).
    var isRepeat = false
    /// Seconds on the system uptime clock (`NSEvent.timestamp`).
    let time: TimeInterval
    /// Caps Lock is engaged (only read when the FUNC latch option is on).
    var capsLock = false

    /// - Parameter event: a keyDown, keyUp or flagsChanged event.
    /// - Returns: the normalised input, or nil for any other event type.
    static func from(_ event: NSEvent) -> RytmKeyInput? {
        let kind: Kind
        switch event.type {
        case .keyDown: kind = .down
        case .keyUp: kind = .up
        case .flagsChanged: kind = .flags
        default: return nil
        }
        return RytmKeyInput(kind: kind, keyCode: event.keyCode, mods: RytmKeyMods(event.modifierFlags),
                            isRepeat: kind == .down && event.isARepeat, time: event.timestamp,
                            capsLock: event.modifierFlags.contains(.capsLock))
    }
}
