import Foundation

/// Bindings of the Rytm keyboard control: contexts (layers), the default map (KeyboardLayoutManager), stored settings
/// (KeyboardSettingsPersistence) and the conflict matrix (ShortcutConflictDetector). RYTM_KEYBOARD.md has the tables.

/// Context a binding lives in. Hold layers apply while their key is held; `pads` and `sequencer` never apply together.
enum RytmKeyLayer: String, Codable, CaseIterable {
    case global, pads, sequencer, sound, trk, function, yes, no, record, retrig
    var hold: RytmHold? {
        switch self {
        case .trk: return .trk
        case .function: return .function
        case .yes: return .yes
        case .no: return .no
        case .record: return .record
        case .retrig: return .retrig
        case .global, .pads, .sequencer, .sound: return nil
        }
    }
    init(hold: RytmHold) {
        switch hold {
        case .trk: self = .trk
        case .function: self = .function
        case .yes: self = .yes
        case .no: self = .no
        case .record: self = .record
        case .retrig: self = .retrig
        }
    }
    var title: String { hold.map { "\($0.title) held" } ?? ["global": "Global", "pads": "Pad capture", "sequencer": "Sequencer layer", "sound": "SOUND view"][rawValue]! }
    /// Two layers that can never be active at the same moment may share a key.
    func excludes(_ other: RytmKeyLayer) -> Bool { Set([self, other]) == [.pads, .sequencer] }
}

/// How a key fires its action.
enum RytmKeyGesture: String, Codable, CaseIterable { case press, long, doubleTap }

struct RytmKeyBinding: Codable, Hashable {
    var actionID: String
    var layer: RytmKeyLayer
    var stroke: RytmKeyStroke
    var gesture: RytmKeyGesture = .press
    var action: RytmKeyAction? { RytmKeyAction.byID[actionID] }

    init(_ action: RytmKeyAction, _ layer: RytmKeyLayer, _ keyCode: UInt16, _ mods: RytmKeyMods = [], gesture: RytmKeyGesture = .press) {
        actionID = action.id; self.layer = layer; stroke = RytmKeyStroke(keyCode: keyCode, mods: mods); self.gesture = gesture
    }
    /// e.g. "⇧Space", "` + F", "V (hold)".
    var title: String {
        let prefix = layer.hold.map { $0 == .function ? "FUNC(⇧) + " : "\(holdKeyTitle($0)) + " } ?? ""
        let suffix = gesture == .long ? " (hold)" : gesture == .doubleTap ? " (double-tap)" : ""
        return prefix + stroke.title + suffix
    }
    private func holdKeyTitle(_ hold: RytmHold) -> String { RytmKeyboardLayoutManager.holdKeyTitle[hold] ?? hold.title }
}

/// Physical arrangement of the 12 pad keys.
enum RytmPadKeyLayout: String, Codable, CaseIterable {
    /// 4 5 6 7 / R T Y U / F G H J, like the Rytm's 3 × 4 pads (bottom row = pads 1–4).
    case standard
    /// 7 8 9 − / 4 5 6 + / 1 2 3 Enter on a numeric keypad.
    case numpad
    var title: String { self == .standard ? "Letters (4567 / RTYU / FGHJ)" : "Numeric keypad" }
    /// Key code per pad 0–11.
    var padKeys: [UInt16] {
        switch self {
        case .standard: return [3, 5, 4, 38, 15, 17, 16, 32, 21, 23, 22, 26]
        case .numpad: return [83, 84, 85, 76, 86, 87, 88, 69, 89, 91, 92, 78]
        }
    }
}

/// Default map (section 3–9 of the brief, with the conflicts in RYTM_KEYBOARD.md resolved).
enum RytmKeyboardLayoutManager {
    /// Trig keys 1–16: Q W E R T Y U I / A S D F G H J K.
    static let trigKeys: [UInt16] = [12, 13, 14, 15, 17, 16, 32, 34, 0, 1, 2, 3, 5, 4, 38, 40]
    /// Hold keys. Tab is NOT TRK: TotalMixHotkey swallows Tab + R / T / E / D / A / O system-wide.
    static let holdKeys: [RytmHold: UInt16] = [.trk: 50, .record: 42, .retrig: 41, .yes: 36, .no: 51]
    static let holdKeyTitle: [RytmHold: String] = [.trk: "`", .record: "\\", .retrig: ";", .yes: "Return", .no: "Delete", .function: "⇧"]
    /// Mode keys PLAY MUTE CHRO SCNE PERF = Z X C V B.
    static let modeKeys: [UInt16] = [6, 7, 8, 9, 11]
    static let fKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100]
    static let digitKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28]

    /// - Parameter padLayout: pad key arrangement.
    /// - Returns: every default binding.
    static func defaults(padLayout: RytmPadKeyLayout = .standard) -> [RytmKeyBinding] {
        typealias B = RytmKeyBinding
        var list: [B] = []
        // Global transport and app.
        list += [B(.play, .global, 49), B(.stop, .global, 49, .shift), B(.dismiss, .global, 53),
                 B(.arrow(.up), .global, 126), B(.arrow(.down), .global, 125), B(.arrow(.left), .global, 123), B(.arrow(.right), .global, 124),
                 B(.pagePrevious, .global, 33), B(.pageNext, .global, 30),
                 B(.lengthShorter, .global, 33, .option), B(.lengthLonger, .global, 30, .option),
                 B(.showReference, .global, 40, .command), B(.showPreferences, .global, 43, .command),
                 B(.toggleCapture, .global, 38, .command), B(.toggleSequencer, .global, 14, .command),
                 B(.copy, .global, 8, .command), B(.paste, .global, 9, .command), B(.clear, .global, 51, .command), B(.undo, .global, 6, .command),
                 B(.velocityUp, .global, 126, .option), B(.velocityDown, .global, 125, .option),
                 B(.fixedVelocity, .global, 45), B(.perfLatch, .global, 46),
                 B(.encoderDecrease, .global, 27), B(.encoderIncrease, .global, 24), B(.encoderReset, .global, 29)]
        list += RytmHold.allCases.compactMap { hold in holdKeys[hold].map { B(.hold(hold), .global, $0) } }
        list.append(B(.selectTrack(12), .global, holdKeys[.trk]!, gesture: .doubleTap))
        list += RytmView.allCases.map { B(.view($0), .global, digitKeys[$0.rawValue], .command) }
        list += RytmPadMode.allCases.map { B(.padMode($0), .global, modeKeys[$0.rawValue]) }
        list += [B(.padModeEdit(.scene), .global, modeKeys[3], gesture: .long), B(.padModeEdit(.performance), .global, modeKeys[4], gesture: .long)]
        list += fKeys.enumerated().map { B(.bank($0.offset), .global, $0.element) }
        list += digitKeys.enumerated().map { B(.encoderSelect($0.offset), .global, $0.element, .option) }
        // SOUND view: arrows walk pages and knobs.
        list += [B(.soundPagePrevious, .sound, 123), B(.soundPageNext, .sound, 124), B(.encoderPrevious, .sound, 126), B(.encoderNext, .sound, 125)]
        // Pads and trigs (exclusive layers).
        list += padLayout.padKeys.enumerated().map { B(.pad($0.offset), .pads, $0.element) }
        list += trigKeys.enumerated().map { B(.trig($0.offset), .sequencer, $0.element) }
        list += [B(.accent, .sequencer, 43), B(.slide, .sequencer, 47), B(.swing, .sequencer, 44), B(.retrigTrig, .sequencer, 37),
                 B(.retrigRate, .sequencer, 37, .option), B(.retrigVelocity, .sequencer, 43, .option)]
        // TRK + pad = select track; TRK + 8 = FX.
        list += padLayout.padKeys.enumerated().map { B(.selectTrack($0.offset), .trk, $0.element) }
        list.append(B(.selectTrack(12), .trk, 28))
        // FUNC (Shift) + key.
        list += padLayout.padKeys.enumerated().map { B(.funcPad($0.offset), .function, $0.element) }
        let funcMenus: [RytmMenu] = [.kit, .sound, .track, .pattern, .song]
        list += funcMenus.enumerated().map { B(.menu($0.element), .function, modeKeys[$0.offset]) }
        list += [B(.copy, .function, holdKeys[.record]!), B(.tapTempo, .function, 39), B(.menu(.scale), .function, 30),
                 B(.menu(.clickTrack), .function, holdKeys[.retrig]!), B(.menu(.quantize), .function, 47),
                 B(.menu(.saveProject), .function, 44), B(.menu(.fixedVelocity), .function, 45)]
        // RECORD held.
        list += [B(.recordLive, .record, 49), B(.recordStep, .record, 49, .shift)]
        // YES / NO held + mode key = save / reload.
        let stores: [RytmStore] = [.kit, .sound, .track, .pattern, .song]
        let storeKeys: [UInt16] = [modeKeys[0], modeKeys[1], modeKeys[2], modeKeys[3], modeKeys[4]]
        list += zip(stores, storeKeys).map { B(.save($0.0), .yes, $0.1) } + zip(stores, storeKeys).map { B(.reload($0.0), .no, $0.1) }
        // Fill / cue fill / chain / song have no hardware path; bound so the reference shows them (FUNC + 1, 2, 3, 0;
        // FUNC + 4 is FUNC + pad 9).
        list += [B(.fill, .function, 18), B(.cueFill, .function, 19), B(.chainMode, .function, 20), B(.songMode, .function, 29)]
        return list
    }
}

/// Interaction timing (application defaults, not hardware timing).
struct RytmKeyTiming: Codable, Equatable {
    var longPress: TimeInterval = 0.45
    var doubleTap: TimeInterval = 0.25
    var repeatDelay: TimeInterval = 0.35
}

/// The app pad velocity, shared by keyboard and mouse pad hits.
struct RytmPadVelocity: Codable, Equatable {
    var level = 100
    var fixed = false
    var fixedLevel = 127
    /// Velocity a pad hit sends now.
    var current: UInt8 { UInt8(min(max(fixed ? fixedLevel : level, 1), 127)) }
}

/// Everything the user can change, stored in UserDefaults and exported as a preset file.
struct RytmKeyboardPreset: Codable, Equatable {
    var version = 1
    var padLayout = RytmPadKeyLayout.standard
    var bindings: [RytmKeyBinding]
    var timing = RytmKeyTiming()
    var capsLockFunc = false
    var altHints = true
    var perfReleaseToZero = true
}

enum RytmPresetError: Error, Equatable { case unreadable, unknownAction(String), badKey(UInt16) }

/// Stored keyboard settings (KeyboardSettingsPersistence). `defaults` is injectable for tests.
final class RytmKeyboardSettings {
    static let presetKey = "rytmKeyboardPreset", captureKey = "rytmKeyboardCapture", velocityKey = "rytmPadVelocity"
    private let defaults: UserDefaults
    private(set) var preset: RytmKeyboardPreset
    /// Musical keyboard capture (pads, trigs, FUNC); app shortcuts with ⌘ always work.
    var capture: Bool { didSet { defaults.set(capture, forKey: Self.captureKey) } }
    var velocity: RytmPadVelocity { didSet { store(velocity, Self.velocityKey) } }

    init(defaults: UserDefaults = monitorDefaults) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.presetKey).flatMap { try? Self.decode($0) }
        preset = stored ?? RytmKeyboardPreset(bindings: RytmKeyboardLayoutManager.defaults())
        capture = defaults.object(forKey: Self.captureKey) as? Bool ?? true
        velocity = defaults.data(forKey: Self.velocityKey).flatMap { try? JSONDecoder().decode(RytmPadVelocity.self, from: $0) } ?? RytmPadVelocity()
    }
    /// Replaces the preset and stores it.
    func update(_ change: (inout RytmKeyboardPreset) -> Void) {
        change(&preset); store(preset, Self.presetKey)
    }
    /// Switches the pad key arrangement, rewriting only the pad-key bindings.
    func setPadLayout(_ layout: RytmPadKeyLayout) {
        update { preset in
            let old = preset.padLayout.padKeys, new = layout.padKeys
            for index in preset.bindings.indices where [.pads, .trk, .function].contains(preset.bindings[index].layer) {
                if let pad = old.firstIndex(of: preset.bindings[index].stroke.keyCode), preset.bindings[index].stroke.mods.isEmpty {
                    preset.bindings[index].stroke = RytmKeyStroke(keyCode: new[pad])
                }
            }
            preset.padLayout = layout
        }
    }
    func restoreDefaults() {
        update { $0 = RytmKeyboardPreset(padLayout: $0.padLayout, bindings: RytmKeyboardLayoutManager.defaults(padLayout: $0.padLayout)) }
    }
    /// Preset file contents (JSON).
    func export() -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(preset)) ?? Data()
    }
    /// Validates and installs a preset file; nothing changes when it is invalid.
    func importPreset(_ data: Data) throws { let preset = try Self.decode(data); update { $0 = preset } }

    /// Validation at the boundary: every action must exist, every key code must be a real key.
    static func decode(_ data: Data) throws -> RytmKeyboardPreset {
        guard let preset = try? JSONDecoder().decode(RytmKeyboardPreset.self, from: data) else { throw RytmPresetError.unreadable }
        for binding in preset.bindings {
            guard binding.action != nil else { throw RytmPresetError.unknownAction(binding.actionID) }
            guard binding.stroke.keyCode < 128 else { throw RytmPresetError.badKey(binding.stroke.keyCode) }
        }
        return preset
    }
    private func store<T: Encodable>(_ value: T, _ key: String) { defaults.set(try? JSONEncoder().encode(value), forKey: key) }
}

// MARK: - ShortcutConflictDetector

struct RytmShortcutConflict: Hashable {
    enum Kind: String, CaseIterable {
        case collision, prefix, longShort, modifier, system, textEntry, layerShadow, heldKey, rollover, external, functionKeys
    }
    let kind: Kind
    let bindings: [RytmKeyBinding]
    let message: String
    /// false = the same key event could mean two actions (must be fixed); true = resolved by design, shown for information.
    let resolved: Bool
}

enum RytmShortcutConflictDetector {
    /// Shortcuts macOS keeps for itself; never bound.
    static let reserved: Set<RytmKeyStroke> = [
        RytmKeyStroke(keyCode: 12, mods: .command), RytmKeyStroke(keyCode: 13, mods: .command), RytmKeyStroke(keyCode: 4, mods: .command),
        RytmKeyStroke(keyCode: 46, mods: .command), RytmKeyStroke(keyCode: 48, mods: .command), RytmKeyStroke(keyCode: 49, mods: .command),
        RytmKeyStroke(keyCode: 50, mods: .command), RytmKeyStroke(keyCode: 53, mods: [.command, .option]),
        RytmKeyStroke(keyCode: 20, mods: [.command, .shift]), RytmKeyStroke(keyCode: 21, mods: [.command, .shift]),
        RytmKeyStroke(keyCode: 23, mods: [.command, .shift]), RytmKeyStroke(keyCode: 49, mods: .control),
        RytmKeyStroke(keyCode: 123, mods: .control), RytmKeyStroke(keyCode: 124, mods: .control),
        RytmKeyStroke(keyCode: 125, mods: .control), RytmKeyStroke(keyCode: 126, mods: .control),
        RytmKeyStroke(keyCode: 12, mods: [.command, .control]), RytmKeyStroke(keyCode: 2, mods: [.command, .option]),
    ]
    /// Keys TotalMixHotkey takes system-wide while Tab is held (its Config.swift): T R O D A E.
    static let totalMixTabTargets: Set<UInt16> = [17, 15, 31, 2, 0, 14]

    /// - Parameter bindings: the full map.
    /// - Returns: every conflict, unresolved first.
    static func conflicts(_ bindings: [RytmKeyBinding]) -> [RytmShortcutConflict] {
        var found: [RytmShortcutConflict] = []
        let holdKeyCodes = Dictionary(bindings.compactMap { binding -> (UInt16, RytmHold)? in
            guard case .hold(let hold)? = binding.action else { return nil }
            return (binding.stroke.keyCode, hold)
        }, uniquingKeysWith: { first, _ in first })
        let groups = Dictionary(grouping: bindings) { "\($0.layer.rawValue)|\($0.stroke.keyCode)|\($0.stroke.mods.rawValue)" }
        for (_, group) in groups {
            for gesture in RytmKeyGesture.allCases {
                let same = group.filter { $0.gesture == gesture }
                if Set(same.map(\.actionID)).count > 1 {
                    found.append(RytmShortcutConflict(kind: .collision, bindings: same, message: "\(same[0].title) in \(same[0].layer.title) is bound to \(same.compactMap { $0.action?.title }.joined(separator: " and ")).", resolved: false))
                }
            }
            if let long = group.first(where: { $0.gesture == .long }), let short = group.first(where: { $0.gesture == .press }) {
                found.append(RytmShortcutConflict(kind: .longShort, bindings: [short, long], message: "\(short.stroke.title): short press fires on release, long press after the hold time; never both.", resolved: true))
            }
        }
        for binding in bindings {
            let stroke = binding.stroke
            if reserved.contains(stroke) {
                found.append(RytmShortcutConflict(kind: .system, bindings: [binding], message: "\(stroke.title) is a macOS system shortcut.", resolved: false))
            }
            if binding.layer == .global, stroke.mods.subtracting(.shift).isEmpty, stroke.keyCode != 53, !(stroke.keyCode >= 96 && stroke.keyCode <= 126 && stroke.keyCode != 109) {
                found.append(RytmShortcutConflict(kind: .textEntry, bindings: [binding], message: "\(stroke.title) types text: inactive while a text field has focus.", resolved: true))
            }
            if RytmKeyboardLayoutManager.fKeys.contains(stroke.keyCode) {
                found.append(RytmShortcutConflict(kind: .functionKeys, bindings: [binding], message: "\(stroke.title) needs fn, or System Settings › Keyboard › 'Use F1, F2, etc. keys as standard function keys'.", resolved: true))
            }
            if case .hold(let hold)? = binding.action {
                if stroke.keyCode == 48 {
                    found.append(RytmShortcutConflict(kind: .external, bindings: [binding], message: "Tab as \(hold.title): TotalMixHotkey swallows Tab + T / R / O / D / A / E system-wide (pads 5–6 would toggle panels).", resolved: false))
                }
                // Any other binding on the hold key itself in an overlapping layer = prefix ambiguity.
                for other in bindings where other != binding && other.stroke == stroke && other.gesture == .press && !other.layer.excludes(binding.layer) && other.layer.hold == nil {
                    found.append(RytmShortcutConflict(kind: .prefix, bindings: [binding, other], message: "\(stroke.title) is both \(hold.title) and \(other.action?.title ?? other.actionID).", resolved: false))
                }
            } else if binding.layer.hold == nil, let hold = holdKeyCodes[stroke.keyCode], stroke.mods.isEmpty, binding.gesture == .press {
                found.append(RytmShortcutConflict(kind: .heldKey, bindings: [binding], message: "\(stroke.title) is the \(hold.title) hold key; \(binding.action?.title ?? "") never fires.", resolved: false))
            }
            if binding.layer == .function {
                // FUNC = Shift: a Shift binding of the same key in a normal layer is ambiguous.
                let shifted = RytmKeyStroke(keyCode: stroke.keyCode, mods: stroke.mods.union(.shift))
                for other in bindings where other.layer.hold == nil && other.stroke == shifted && other.gesture == binding.gesture {
                    found.append(RytmShortcutConflict(kind: .modifier, bindings: [binding, other], message: "⇧\(rytmKeyName(stroke.keyCode)) is both FUNC + \(rytmKeyName(stroke.keyCode)) and \(other.action?.title ?? "").", resolved: false))
                }
            }
            if let hold = binding.layer.hold, hold != .function, !stroke.mods.isEmpty {
                found.append(RytmShortcutConflict(kind: .rollover, bindings: [binding], message: "\(binding.title) needs three keys at once; cheap keyboards may ghost.", resolved: true))
            }
            if binding.layer.hold == nil, binding.layer != .global {
                let shadowed = bindings.filter { $0.layer == .global && $0.stroke == stroke && $0.gesture == binding.gesture }
                if !shadowed.isEmpty {
                    found.append(RytmShortcutConflict(kind: .layerShadow, bindings: [binding] + shadowed, message: "\(stroke.title): \(binding.layer.title) wins over Global (\(shadowed.compactMap { $0.action?.title }.joined(separator: ", "))).", resolved: true))
                }
            }
        }
        return found.sorted { ($0.resolved ? 1 : 0, $0.kind.rawValue, $0.message) < ($1.resolved ? 1 : 0, $1.kind.rawValue, $1.message) }
    }
}
