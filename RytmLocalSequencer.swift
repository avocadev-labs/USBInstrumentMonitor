import Foundation

/// Local step editor behind the SEQUENCER keyboard layer. No verified way exists to write a pattern, trig or p-lock to the
/// Rytm (the pattern work buffer is only read, RytmTrigParams.swift), so everything here is class D: an editor state on the
/// Mac, labelled as such on screen, never presented as the machine's pattern.

/// Trig conditions as the Rytm names them (manual 11.5.2), a subset of the A:B ratios.
let rytmTrigConditions = ["—", "FILL", "!FILL", "PRE", "!PRE", "NEI", "!NEI", "1ST", "!1ST", "25%", "50%", "75%",
                          "1:2", "2:2", "1:3", "2:3", "3:3", "1:4", "2:4", "3:4", "4:4"]

struct RytmLocalTrig: Codable, Equatable {
    /// Parameter locks by parameter label (e.g. "FLTR FRQ") → value.
    var locks: [String: Int] = [:]
    /// Microtiming in 1/384 steps, −23…+23.
    var micro = 0
    var condition = 0
    var accent = false, slide = false, swing = false
    var retrig = false, retrigRate = 9, retrigVelocity = 0
}

struct RytmLocalPattern: Codable, Equatable {
    static let tracks = 13, maxLength = 64
    var length = 16
    /// Per track (0–11 drums, 12 FX): step → trig.
    var steps: [[Int: RytmLocalTrig]] = Array(repeating: [:], count: tracks)
    var pages: Int { (length + 15) / 16 }
}

/// What Copy / Paste / Clear act on, resolved from the context (brief section 7).
enum RytmClipTarget: Equatable {
    case trigs(track: Int, steps: [Int]), page(track: Int, page: Int), track(Int), pattern
    case scene(Int), performance(Int), sound(Int)

    var title: String {
        switch self {
        case .trigs(let track, let steps): return "\(rytmTrackNames[track].split(separator: " ")[0]) trig\(steps.count > 1 ? "s" : "") \(steps.map { String($0 + 1) }.joined(separator: ","))"
        case .page(let track, let page): return "\(rytmTrackNames[track].split(separator: " ")[0]) page \(page + 1)"
        case .track(let track): return "track \(rytmTrackNames[track])"
        case .pattern: return "whole pattern"
        case .scene(let n): return "scene \(n + 1)"
        case .performance(let n): return "performance macro \(n + 1)"
        case .sound(let track): return "\(rytmTrackNames[track].split(separator: " ")[0]) sound"
        }
    }
    /// true when the local editor owns the data (Undo possible); scene, perf and sound live only on the Rytm.
    var isLocal: Bool {
        switch self {
        case .trigs, .page, .track, .pattern: return true
        case .scene, .performance, .sound: return false
        }
    }
}

/// Clipboard contents, typed by what was copied.
enum RytmLocalClip: Equatable {
    case trigs([RytmLocalTrig?]), page([RytmLocalTrig?]), track([Int: RytmLocalTrig]), pattern(RytmLocalPattern)
    var kind: String {
        switch self {
        case .trigs: return "trigs"
        case .page: return "page"
        case .track: return "track"
        case .pattern: return "pattern"
        }
    }
}

final class RytmLocalSequencer {
    static let storeKey = "rytmLocalPattern"
    private let defaults: UserDefaults
    private(set) var pattern: RytmLocalPattern
    var page = 0 { didSet { page = min(max(page, 0), pattern.pages - 1) } }
    private(set) var clipboard: RytmLocalClip?
    private var undoStack: [RytmLocalPattern] = []

    init(defaults: UserDefaults = monitorDefaults) {
        self.defaults = defaults
        pattern = defaults.data(forKey: Self.storeKey).flatMap { try? JSONDecoder().decode(RytmLocalPattern.self, from: $0) } ?? RytmLocalPattern()
    }

    /// - Parameter key: trig key 0–15 of the shown page.
    /// - Returns: the step index in the pattern.
    func step(forKey key: Int) -> Int { page * 16 + key }
    func trig(track: Int, step: Int) -> RytmLocalTrig? { pattern.steps[track][step] }

    /// Adds or removes a trig.
    func toggle(track: Int, step: Int) {
        edit { $0.steps[track][step] = $0.steps[track][step] == nil ? RytmLocalTrig() : nil }
    }
    /// Changes a trig, creating it first (a lock on an empty step makes a trig, as on the Rytm).
    func update(track: Int, steps: [Int], undoable: Bool = true, _ change: (inout RytmLocalTrig) -> Void) {
        edit(undoable: undoable) { pattern in
            for step in steps { var trig = pattern.steps[track][step] ?? RytmLocalTrig(); change(&trig); pattern.steps[track][step] = trig }
        }
    }
    /// Pattern length in whole pages, 16–64.
    func setLength(_ length: Int) {
        edit { $0.length = min(max(length, 16), RytmLocalPattern.maxLength) }
        page = min(page, pattern.pages - 1)
    }

    /// - Returns: what was copied, for the status line.
    func copy(_ target: RytmClipTarget) -> String {
        switch target {
        case .trigs(let track, let steps): clipboard = .trigs(steps.map { pattern.steps[track][$0] })
        case .page(let track, let page): clipboard = .page((page * 16..<page * 16 + 16).map { pattern.steps[track][$0] })
        case .track(let track): clipboard = .track(pattern.steps[track])
        case .pattern: clipboard = .pattern(pattern)
        case .scene, .performance, .sound: return "Copy \(target.title): not possible from the Mac (no remote copy on the Rytm)."
        }
        return "Copied \(target.title) (local editor)."
    }
    /// - Returns: what happened, for the status line.
    func paste(_ target: RytmClipTarget) -> String {
        guard target.isLocal else { return "Paste \(target.title): not possible from the Mac (no remote paste on the Rytm)." }
        guard let clipboard else { return "Nothing copied yet." }
        switch (clipboard, target) {
        case (.trigs(let trigs), .trigs(let track, let steps)):
            edit { pattern in for (offset, step) in steps.enumerated() { pattern.steps[track][step] = trigs[offset % trigs.count] } }
        case (.page(let trigs), .page(let track, let page)):
            edit { pattern in for (offset, trig) in trigs.enumerated() { pattern.steps[track][page * 16 + offset] = trig } }
        case (.track(let steps), .track(let track)): edit { $0.steps[track] = steps }
        case (.pattern(let copied), .pattern): edit { $0 = copied }
        default: return "The clipboard holds \(clipboard.kind); it cannot be pasted on the \(target.title)."
        }
        return "Pasted on \(target.title) (local editor, ⌘Z undoes)."
    }
    /// - Returns: what was cleared, for the status line.
    func clear(_ target: RytmClipTarget) -> String {
        switch target {
        case .trigs(let track, let steps): edit { pattern in steps.forEach { pattern.steps[track][$0] = nil } }
        case .page(let track, let page): edit { pattern in (page * 16..<page * 16 + 16).forEach { pattern.steps[track][$0] = nil } }
        case .track(let track): edit { $0.steps[track] = [:] }
        case .pattern: edit { $0 = RytmLocalPattern(length: $0.length) }
        case .scene, .performance, .sound: return "Clear \(target.title): not possible from the Mac (no remote clear on the Rytm)."
        }
        return "Cleared \(target.title) (local editor, ⌘Z undoes)."
    }
    /// - Returns: false when there is nothing to undo.
    func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        pattern = previous; page = min(page, pattern.pages - 1); save()
        return true
    }

    private func edit(undoable: Bool = true, _ change: (inout RytmLocalPattern) -> Void) {
        let before = pattern
        change(&pattern)
        guard pattern != before else { return }
        if undoable { undoStack.append(before); if undoStack.count > 100 { undoStack.removeFirst() } }
        save()
    }
    private func save() { defaults.set(try? JSONEncoder().encode(pattern), forKey: Self.storeKey) }
}
