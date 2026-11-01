import Foundation

/// The Rytm keyboard engine: which context a key belongs to (KeyboardContextResolver) and what a press, hold, long press,
/// double tap or release means (the gesture state machine). Pure: time comes in with each event, and the host calls
/// `tick` at `nextDeadline`, so every rule is testable without AppKit.

/// What the panel looks like when a key arrives.
struct RytmKeyEnvironment: Equatable {
    /// A text field, search field or naming dialog has focus: it gets every key.
    var textFocus = false
    /// A modal dialog, sheet or confirmation prompt is up: it gets every key.
    var modal = false
    /// Musical keyboard capture is on (pads, trigs, holds, FUNC). ⌘ shortcuts work either way.
    var capture = true
    /// The sequencer keyboard layer is on (trig keys instead of pad keys).
    var sequencer = false
    var view = RytmView.pads
    /// Caps Lock latches FUNC (optional).
    var capsLockFunc = false
}

enum RytmKeyPhase: Equatable {
    case down, up
    /// Keyboard auto-repeat of a held key (only for actions that repeat).
    case repeated
    /// The key is forgotten without its normal release meaning (focus lost, modal, disconnect).
    case cancel
}

/// One semantic action with its phase, as the dispatcher receives it.
struct RytmKeyCommand: Equatable {
    let action: RytmKeyAction
    let phase: RytmKeyPhase
    /// Shift was down (coarse for encoders / arrows).
    var shift = false
    var layer = RytmKeyLayer.global
}

/// What the host does with the event.
struct RytmKeyResult: Equatable {
    /// true = the event is ours and must not reach AppKit.
    var consumed = false
    var commands: [RytmKeyCommand] = []
}

/// Context priority (brief section 2): text, modal, held modifiers, pad or sequencer layer, page, global.
enum RytmKeyContextResolver {
    /// - Parameters: env: panel state; holds: hold keys down now (FUNC included).
    /// - Returns: the layers to search, first match wins; empty while text or a modal owns the keyboard.
    static func layers(_ env: RytmKeyEnvironment, holds: [RytmHold]) -> [RytmKeyLayer] {
        guard !env.textFocus, !env.modal else { return [] }
        guard env.capture else { return [.global] }
        let order: [RytmHold] = [.trk, .record, .retrig, .yes, .no, .function]
        var layers = order.filter(holds.contains).map(RytmKeyLayer.init(hold:))
        layers.append(env.sequencer ? .sequencer : .pads)
        if env.view == .sampler { layers.append(.sound) }
        layers.append(.global)
        return layers
    }
}

final class RytmKeyboardEngine {
    var bindings: [RytmKeyBinding] { didSet { index() } }
    var timing: RytmKeyTiming

    private struct Held { let command: RytmKeyCommand }
    private struct HoldKey { let hold: RytmHold; var used = false }
    private struct Pending { let press: RytmKeyBinding?; let long: RytmKeyBinding; let deadline: TimeInterval; var fired = false; let shift: Bool }

    private var table: [String: RytmKeyBinding] = [:]
    /// Keys down whose action needs its key-up (pads, trigs, …).
    private var down: [UInt16: Held] = [:]
    /// Hold keys down (TRK, RECORD, …); FUNC is tracked separately from Shift.
    private var holdKeys: [UInt16: HoldKey] = [:]
    private var functionHeld = false
    private var pending: [UInt16: Pending] = [:]
    private var lastTap: [UInt16: TimeInterval] = [:]
    /// Keys swallowed on the way down whose up must be swallowed too.
    private var swallowed: Set<UInt16> = []

    init(bindings: [RytmKeyBinding], timing: RytmKeyTiming = RytmKeyTiming()) {
        self.bindings = bindings; self.timing = timing; index()
    }
    private func index() {
        table = [:]
        for binding in bindings where binding.action != nil { table[Self.key(binding.layer, binding.stroke, binding.gesture)] = binding }
    }
    private static func key(_ layer: RytmKeyLayer, _ stroke: RytmKeyStroke, _ gesture: RytmKeyGesture) -> String {
        "\(layer.rawValue)|\(stroke.keyCode)|\(stroke.mods.rawValue)|\(gesture.rawValue)"
    }
    private func lookup(_ layer: RytmKeyLayer, _ stroke: RytmKeyStroke, _ gesture: RytmKeyGesture = .press) -> RytmKeyBinding? {
        table[Self.key(layer, stroke, gesture)]
    }

    /// Hold keys down now, FUNC included.
    var holds: [RytmHold] { holdKeys.values.map(\.hold) + (functionHeld ? [.function] : []) }
    /// Earliest long-press deadline; the host calls `tick` then.
    var nextDeadline: TimeInterval? { pending.values.filter { !$0.fired }.map(\.deadline).min() }
    /// Keys whose release still matters.
    var isIdle: Bool { down.isEmpty && holdKeys.isEmpty && !functionHeld && pending.isEmpty }

    /// - Parameters: input: one normalised event; env: the panel's state at that moment.
    /// - Returns: whether the event is consumed and the actions it fires.
    func handle(_ input: RytmKeyInput, env: RytmKeyEnvironment) -> RytmKeyResult {
        switch input.kind {
        case .flags: return flags(input, env: env)
        case .up: return up(input.keyCode)
        case .down: return keyDown(input, env: env)
        }
    }

    /// Long presses whose time has come.
    func tick(now: TimeInterval) -> [RytmKeyCommand] {
        var commands: [RytmKeyCommand] = []
        for (keyCode, item) in pending where !item.fired && now >= item.deadline {
            pending[keyCode]?.fired = true
            commands += tap(item.long.action!, layer: item.long.layer, shift: item.shift)
        }
        return commands
    }

    /// Forgets every held key (focus lost, modal opened, device gone): `.cancel` for each, nothing fires on release.
    func releaseAll() -> [RytmKeyCommand] {
        var commands = down.values.map { RytmKeyCommand(action: $0.command.action, phase: .cancel, shift: false, layer: $0.command.layer) }
        commands += holdKeys.values.map { RytmKeyCommand(action: .hold($0.hold), phase: .cancel) }
        if functionHeld { commands.append(RytmKeyCommand(action: .hold(.function), phase: .cancel)) }
        swallowed.formUnion(down.keys); swallowed.formUnion(holdKeys.keys); swallowed.formUnion(pending.keys)
        down = [:]; holdKeys = [:]; pending = [:]; functionHeld = false
        return commands
    }

    private func flags(_ input: RytmKeyInput, env: RytmKeyEnvironment) -> RytmKeyResult {
        // FUNC = Shift (or a Caps Lock latch) only while capture is on and nothing else owns the keyboard.
        let shift = input.mods.contains(.shift) || (env.capsLockFunc && input.capsLock)
        let wanted = shift && env.capture && !env.textFocus && !env.modal
        guard wanted != functionHeld else { return RytmKeyResult() }
        functionHeld = wanted
        if wanted { return RytmKeyResult(consumed: false, commands: [RytmKeyCommand(action: .hold(.function), phase: .down)]) }
        return RytmKeyResult(consumed: false, commands: [RytmKeyCommand(action: .hold(.function), phase: .up)])
    }

    private func keyDown(_ input: RytmKeyInput, env: RytmKeyEnvironment) -> RytmKeyResult {
        let code = input.keyCode
        if input.isRepeat {
            if let held = down[code] {
                guard held.command.action.repeats else { return RytmKeyResult(consumed: true) }
                return RytmKeyResult(consumed: true, commands: [RytmKeyCommand(action: held.command.action, phase: .repeated, shift: input.mods.contains(.shift), layer: held.command.layer)])
            }
            return RytmKeyResult(consumed: holdKeys[code] != nil || pending[code] != nil || swallowed.contains(code))
        }
        // A fresh press of a key we still think is down (its up went elsewhere): release it first.
        var prefix: [RytmKeyCommand] = []
        if down[code] != nil || holdKeys[code] != nil { prefix = up(code).commands }
        swallowed.remove(code)
        let layers = RytmKeyContextResolver.layers(env, holds: holds)
        let stroke = RytmKeyStroke(keyCode: code, mods: input.mods)
        let shift = input.mods.contains(.shift)
        for layer in layers {
            // FUNC is Shift itself: its layer is matched without Shift.
            let match = layer == .function ? RytmKeyStroke(keyCode: code, mods: input.mods.subtracting(.shift)) : stroke
            guard let binding = find(layer, match, env: env), let action = binding.action else { continue }
            if let hold = layer.hold { markUsed(hold) }
            var result = start(binding, action: action, code: code, time: input.time, shift: shift)
            result.commands = prefix + result.commands
            return result
        }
        return RytmKeyResult(consumed: false, commands: prefix)
    }

    /// The binding for a stroke in one layer, with the "Shift = coarse" fallback for encoders and arrows.
    private func find(_ layer: RytmKeyLayer, _ stroke: RytmKeyStroke, env: RytmKeyEnvironment) -> RytmKeyBinding? {
        // ⌘ / ⌃ shortcuts belong to the app layer only, and work without capture.
        if !env.capture && layer == .global && !stroke.mods.contains(.command) { return nil }
        let candidates = [lookup(layer, stroke), lookup(layer, stroke, .long), lookup(layer, stroke, .doubleTap)]
        if let found = candidates.compactMap({ $0 }).first { return found }
        guard stroke.mods.contains(.shift), layer.hold == nil else { return nil }
        let plain = RytmKeyStroke(keyCode: stroke.keyCode, mods: stroke.mods.subtracting(.shift))
        guard let binding = lookup(layer, plain), binding.action?.shiftIsCoarse == true else { return nil }
        return binding
    }

    private func start(_ binding: RytmKeyBinding, action: RytmKeyAction, code: UInt16, time: TimeInterval, shift: Bool) -> RytmKeyResult {
        let layer = binding.layer, stroke = binding.stroke
        let press = lookup(layer, stroke), long = lookup(layer, stroke, .long), double = lookup(layer, stroke, .doubleTap)
        var commands: [RytmKeyCommand] = []
        // Double tap: the second press within the window fires the double-tap action.
        if let double, let last = lastTap[code], time - last <= timing.doubleTap {
            lastTap[code] = nil
            commands += tap(double.action!, layer: layer, shift: shift)
            if case .hold(let hold)? = press?.action { holdKeys[code] = HoldKey(hold: hold, used: true) }
            else { swallowed.insert(code) }
            return RytmKeyResult(consumed: true, commands: commands)
        }
        if double != nil { lastTap[code] = time }
        if let long {
            // Pending short press: decided at release or when the long-press time passes, never both.
            pending[code] = Pending(press: press, long: long, deadline: time + timing.longPress, shift: shift)
            return RytmKeyResult(consumed: true)
        }
        let chosen = press ?? binding
        if case .hold(let hold)? = chosen.action {
            holdKeys[code] = HoldKey(hold: hold)
            return RytmKeyResult(consumed: true, commands: [RytmKeyCommand(action: .hold(hold), phase: .down, shift: shift, layer: layer)])
        }
        let command = RytmKeyCommand(action: chosen.action!, phase: .down, shift: shift, layer: layer)
        down[code] = Held(command: command)
        return RytmKeyResult(consumed: true, commands: [command])
    }

    private func up(_ code: UInt16) -> RytmKeyResult {
        if let item = pending.removeValue(forKey: code) {
            guard !item.fired, let press = item.press?.action else { return RytmKeyResult(consumed: true) }
            return RytmKeyResult(consumed: true, commands: tap(press, layer: item.long.layer, shift: item.shift))
        }
        if let held = down.removeValue(forKey: code) {
            let command = held.command
            return RytmKeyResult(consumed: true, commands: [RytmKeyCommand(action: command.action, phase: .up, shift: command.shift, layer: command.layer)])
        }
        if let hold = holdKeys.removeValue(forKey: code) {
            var commands = [RytmKeyCommand(action: .hold(hold.hold), phase: .up)]
            // A hold key pressed alone does its own job on release (RECORD, YES, NO), unless a combination used it.
            if !hold.used, let tap = hold.hold.tapAction { commands += self.tap(tap, layer: .global, shift: false) }
            return RytmKeyResult(consumed: true, commands: commands)
        }
        return RytmKeyResult(consumed: swallowed.remove(code) != nil)
    }

    private func tap(_ action: RytmKeyAction, layer: RytmKeyLayer, shift: Bool) -> [RytmKeyCommand] {
        [RytmKeyCommand(action: action, phase: .down, shift: shift, layer: layer), RytmKeyCommand(action: action, phase: .up, shift: shift, layer: layer)]
    }
    private func markUsed(_ hold: RytmHold) {
        for (code, item) in holdKeys where item.hold == hold { holdKeys[code]?.used = true }
    }
}
