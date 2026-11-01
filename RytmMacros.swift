import Foundation

// Analog Rytm MKII Scene and Performance assignments, read from the kit work-buffer dump (SysEx 0x58, FW 1.70+ layout).
// Layout and what is / is not confirmed on hardware: RYTM_MACROS.md.

/// Which of the kit's two lock pools a pad belongs to.
enum RytmMacroKind: Int {
    case scene, performance
    var short: String { self == .scene ? "SCENE" : "PERF" }
    /// First byte of the pool in the decoded kit.
    var poolOffset: Int { self == .scene ? RytmMacroLayout.scenePool : RytmMacroLayout.perfPool }
}

/// Byte layout of the pools (libanalogrytm `ar_kit_t` perf_ctl / scene_ctl, entry fields from its OS 1.31 notes).
enum RytmMacroLayout {
    static let perfPool = 0x842, scenePool = 0x917
    /// The manual: "a total of 48 different parameters may be locked to any of the 12 [scenes | performance macros]".
    static let entries = 48, entrySize = 4
    /// Decoded size of a FW 1.70+ kit; other sizes put the pools elsewhere, so they are refused.
    static let kitSize = 0xA32
    /// Track byte of an empty entry, and of the FX track.
    static let emptyTrack = 0xFF, fxTrack = 12
    /// FX parameter id i sits at kit offset `fxParams + 2 i` (delay TIM @0x7CA … LFO DEP @0x812).
    static let fxParams = 0x7CA
    /// Active scene 0–11 (libanalogrytm `current_scene_id`; not yet confirmed against a scene change on this Rytm).
    static let currentScene = 0x9D8
}

/// The Rytm's active scene from a decoded kit.
/// - Parameter kit: decoded kit work buffer.
/// - Returns: 0–11, or nil for another kit version or an out-of-range byte (then no pad is lit blue).
func rytmActiveScene(kit: [UInt8]) -> Int? {
    guard kit.count == RytmMacroLayout.kitSize, kit[RytmMacroLayout.currentScene] < 12 else { return nil }
    return Int(kit[RytmMacroLayout.currentScene])
}

/// One raw pool entry: [value, track, parameter id, pad].
struct RytmMacroLock: Equatable {
    /// Entry index 0–47 in the pool.
    let slot: Int
    let pad: Int
    /// 0–11 drum tracks, 12 = FX.
    let track: Int
    let parameter: Int
    /// Scene: the locked value (7-bit, absolute). Performance: the signed modulation depth.
    let value: UInt8
    var signedValue: Int { Int(Int8(bitPattern: value)) }
}

/// The pool as read, or why its bytes do not fit the layout (then nothing is interpreted).
enum RytmMacroPool: Equatable {
    case locks([RytmMacroLock])
    case unreadable(String)
}

/// Reads one pool out of a decoded kit dump.
/// - Parameters:
///   - kit: decoded kit work buffer.
///   - kind: scene or performance pool.
/// - Returns: the used entries, or `.unreadable` when the kit is another version or an entry is out of range.
func rytmMacroPool(kit: [UInt8], kind: RytmMacroKind) -> RytmMacroPool {
    guard kit.count == RytmMacroLayout.kitSize else {
        return .unreadable("Kit dump is \(kit.count) bytes, not the FW 1.70+ size \(RytmMacroLayout.kitSize); pool position unknown.")
    }
    var locks: [RytmMacroLock] = []
    for slot in 0..<RytmMacroLayout.entries {
        let start = kind.poolOffset + slot * RytmMacroLayout.entrySize
        let track = Int(kit[start + 1]), pad = Int(kit[start + 3])
        if track == RytmMacroLayout.emptyTrack { continue }
        guard track <= RytmMacroLayout.fxTrack, pad < 12 else {
            return .unreadable(String(format: "%@ entry %d reads track %d / pad %d (bytes %@): layout does not match this firmware.",
                                      kind.short, slot + 1, track, pad, rytmHex(Array(kit[start..<start + 4]))))
        }
        locks.append(RytmMacroLock(slot: slot, pad: pad, track: track, parameter: Int(kit[start + 2]), value: kit[start]))
    }
    return .locks(locks)
}

/// Locks per pad (12 counts), for the pad badges.
func rytmMacroCounts(_ locks: [RytmMacroLock]) -> [Int] {
    locks.reduce(into: [Int](repeating: 0, count: 12)) { $0[$1.pad] += 1 }
}

// MARK: Parameter names

/// A lockable parameter: page and label as on the Rytm's screen, and the table entry that reads and formats its value.
struct RytmMacroParameter {
    let page: String
    let param: RytmParam
    var name: String { "\(page) \(param.label)" }
}

/// LFO DST holds a dump code, not the CC 105 index `RytmParam` expects; macros show the raw value instead of a wrong name.
private func plain(_ param: RytmParam) -> RytmParam {
    param.format == .lfoDestination ? RytmParam(param.label, cc: param.cc, nrpn: param.nrpn, offset: param.offset, range: param.range) : param
}

/// Drum-track parameter id → parameter. Id c is the sound value at offset 0x1C + 2c (same ids as pattern p-locks and the
/// LFO destinations); SYN 1–8 take their names from the track's machine.
/// - Parameters:
///   - id: parameter id from the pool entry.
///   - machine: the track's machine, for the SRC page; nil when unknown.
/// - Returns: nil for an id this table does not know, or an SRC slot the machine does not use.
func rytmMacroSoundParameter(_ id: Int, machine: RytmMachine?) -> RytmMacroParameter? {
    if (0..<8).contains(id) { return machine?.slots[id].map { RytmMacroParameter(page: "SRC", param: plain($0)) } }
    if id == 32 { return RytmMacroParameter(page: "AMP", param: RytmParam("ACC", cc: 0, nrpn: 0, offset: 0x5C)) }
    let offset = RytmSoundOffset.synth + 2 * id
    for (page, table) in [("SMPL", rytmSampleParams), ("FLTR", rytmFilterParams), ("AMP", rytmAmpParams), ("LFO", rytmLFOParams)] {
        if let param = table.first(where: { $0.offset == offset }) { return RytmMacroParameter(page: page, param: plain(param)) }
    }
    return nil
}

private func fx(_ page: String, _ label: String, _ id: Int, _ format: RytmValueFormat = .plain, fine: Bool = false) -> (Int, RytmMacroParameter) {
    var range = fine ? 0...16383 : 0...127
    if case .list(let names) = format { range = 0...(names.count - 1) }
    return (id, RytmMacroParameter(page: page, param: RytmParam(label, cc: 0, nrpn: 0, offset: 2 * id, range: range, fine: fine, format: format)))
}

/// FX-track parameter id → parameter (libanalogrytm AR_FX_PLOCK_TYPE_*; offsets relative to `RytmMacroLayout.fxParams`).
let rytmMacroFXParameters: [Int: RytmMacroParameter] = Dictionary(uniqueKeysWithValues: [
    fx("DELAY", "TIM", 0), fx("DELAY", "PNG", 1, .list(["OFF", "ON"])), fx("DELAY", "WID", 2, .bipolar), fx("DELAY", "FDB", 3),
    fx("DELAY", "HPF", 4), fx("DELAY", "LPF", 5), fx("DELAY", "REV", 6), fx("DELAY", "VOL", 7),
    fx("DIST", "DOV", 8), fx("DIST", "DEL", 9),
    fx("REVERB", "PRE", 10), fx("REVERB", "DEC", 11), fx("REVERB", "FRQ", 12), fx("REVERB", "GAI", 13),
    fx("REVERB", "HPF", 14), fx("REVERB", "LPF", 15), fx("REVERB", "VOL", 16),
    fx("DIST", "REV", 17), fx("DIST", "AMT", 18), fx("DIST", "SYM", 19, .bipolar),
    fx("COMP", "THR", 21), fx("COMP", "ATK", 22), fx("COMP", "RLS", 23), fx("COMP", "RAT", 24),
    fx("COMP", "SEQ", 25, .list(["OFF", "LPF", "HPF", "HIT"])), fx("COMP", "MUP", 26), fx("COMP", "MIX", 27), fx("COMP", "VOL", 28),
    fx("LFO", "SPD", 29, .bipolar), fx("LFO", "MUL", 30, .list(rytmLFOMultipliers)), fx("LFO", "FAD", 31, .bipolar), fx("LFO", "DST", 32),
    fx("LFO", "WAV", 33, .list(rytmLFOWaves)), fx("LFO", "SPH", 34), fx("LFO", "MOD", 35, .list(rytmLFOModes)),
    fx("LFO", "DEP", 36, .depth, fine: true),
])

// MARK: Assignments

/// One lock resolved against the kit: names, the track's current (base) value and the value the scene or macro produces.
struct RytmMacroAssignment {
    let lock: RytmMacroLock
    let kind: RytmMacroKind
    /// nil = id unknown to the tables; the row then shows the raw id and value only.
    let parameter: RytmMacroParameter?
    /// Machine name of a drum track ("BD HARD"), nil for FX.
    let machine: String?
    /// The track's own value in the kit, in the parameter's knob scale (two-byte values = MSB × 128 + LSB).
    let base: Int?

    var trackName: String { lock.track == RytmMacroLayout.fxTrack ? "FX" : rytmPadName(lock.track) }
    var parameterName: String { parameter?.name ?? "PARAM #\(lock.parameter)" }
    /// One step of the stored 7-bit value in knob units.
    private var step: Int { parameter?.param.fine == true ? 128 : 1 }
    /// Performance: the signed depth in knob units. Scene: target − base.
    var change: Int? {
        switch kind {
        case .performance: return lock.signedValue * step
        case .scene: return target.flatMap { target in base.map { target - $0 } }
        }
    }
    /// Scene: the locked value. Performance: base + full depth (maximum pressure), clamped like the machine does.
    var target: Int? {
        guard let param = parameter?.param else { return nil }
        switch kind {
        case .scene: return clamp(Int(lock.value) * step, param)
        case .performance: return base.map { clamp($0 + lock.signedValue * step, param) }
        }
    }
    /// The value the macro produces at a pad pressure (0–1); scenes ignore pressure.
    func value(pressure: Double) -> Int? {
        guard kind == .performance, let base, let param = parameter?.param else { return target }
        return clamp(base + Int((Double(lock.signedValue * step) * pressure).rounded()), param)
    }
    /// Position of a value inside the parameter's range, 0–1.
    func fraction(_ value: Int?) -> Double? {
        guard let value, let range = parameter?.param.range, range.upperBound > range.lowerBound else { return nil }
        return Double(value - range.lowerBound) / Double(range.upperBound - range.lowerBound)
    }
    func display(_ value: Int?) -> String { parameter.map { $0.param.display(value) } ?? (value.map(String.init) ?? "--") }
    /// "+24" / "−12" in the Rytm's 7-bit steps; "±0" when a scene keeps the value.
    var changeText: String {
        guard let change else { return kind == .scene ? "?" : String(format: "%+d raw", lock.signedValue) }
        let steps = change / step
        return steps == 0 ? "±0" : steps > 0 ? "+\(steps)" : "−\(-steps)"
    }
    private func clamp(_ value: Int, _ param: RytmParam) -> Int { min(max(value, param.range.lowerBound), param.range.upperBound) }
}

/// Every lock of one pad, resolved against the kit and ordered by track (FX last), then by parameter id.
/// - Parameters:
///   - locks: the pool's used entries.
///   - pad: 0–11.
///   - kind: scene or performance.
///   - kit: the decoded kit the pool came from (base values, machines, FX values).
func rytmMacroAssignments(_ locks: [RytmMacroLock], pad: Int, kind: RytmMacroKind, kit: [UInt8]) -> [RytmMacroAssignment] {
    let fxBlock = kit.count >= RytmMacroLayout.fxParams + RytmSoundOffset.soundSize
        ? Array(kit[RytmMacroLayout.fxParams..<RytmMacroLayout.fxParams + RytmSoundOffset.soundSize]) : []
    return locks.filter { $0.pad == pad }.sorted { ($0.track, $0.parameter, $0.slot) < ($1.track, $1.parameter, $1.slot) }.map { lock in
        if lock.track == RytmMacroLayout.fxTrack {
            let parameter = rytmMacroFXParameters[lock.parameter]
            return RytmMacroAssignment(lock: lock, kind: kind, parameter: parameter, machine: nil, base: parameter?.param.value(in: fxBlock))
        }
        let sound = rytmTrackSound(kit: kit, track: lock.track)
        let machine = sound.flatMap { rytmMachines[Int($0[RytmSoundOffset.machine])] }
        let parameter = rytmMacroSoundParameter(lock.parameter, machine: machine)
        return RytmMacroAssignment(lock: lock, kind: kind, parameter: parameter, machine: machine?.name, base: sound.flatMap { parameter?.param.value(in: $0) })
    }
}

/// Decoder self-test on synthetic kits; sends no MIDI. Prints one PASS line.
func rytmMacroSelfTest() -> String {
    var kit = [UInt8](repeating: 0, count: RytmMacroLayout.kitSize)
    for kind in [RytmMacroKind.scene, .performance] {
        for slot in 0..<48 { kit.replaceSubrange(kind.poolOffset + slot * 4..<kind.poolOffset + slot * 4 + 4, with: [0xFF, 0xFF, 0, 0xFF]) }
    }
    precondition(rytmMacroPool(kit: kit, kind: .scene) == .locks([]) && rytmMacroPool(kit: kit, kind: .performance) == .locks([]),
                 "the empty pattern of the user's KIT 6 dump (ff ff 00 ff) decodes to no locks")
    // SD (track 1) SD HARD, TUN 64 (+0), FLT FRQ 100; FX delay FDB 40.
    let sd = RytmSoundOffset.kitTracks + RytmSoundOffset.soundSize
    kit[sd + RytmSoundOffset.machine] = 2; kit[sd + 0x2C] = 64; kit[sd + 0x44] = 100; kit[sd + 0x1E] = 64; kit[RytmMacroLayout.fxParams + 6] = 40
    func put(_ kind: RytmMacroKind, _ slot: Int, _ bytes: [UInt8]) { kit.replaceSubrange(kind.poolOffset + slot * 4..<kind.poolOffset + slot * 4 + 4, with: bytes) }
    put(.performance, 0, [24, 1, 8, 2])        // PERF 3: SD SMPL TUN +24
    put(.performance, 5, [0xEC, 1, 20, 2])     // PERF 3: SD FLTR FRQ −20
    put(.performance, 9, [0x7F, 12, 3, 2])     // PERF 3: FX DELAY FDB +127 (clamps)
    put(.scene, 47, [0x41, 1, 1, 11])          // SCENE 12: SD SRC TUN = 65
    guard case .locks(let perf) = rytmMacroPool(kit: kit, kind: .performance), case .locks(let scene) = rytmMacroPool(kit: kit, kind: .scene) else {
        preconditionFailure("synthetic pools decode")
    }
    precondition(rytmMacroCounts(perf)[2] == 3 && rytmMacroCounts(scene)[11] == 1 && rytmMacroCounts(perf).reduce(0, +) == 3, "badge counts per pad")
    let rows = rytmMacroAssignments(perf, pad: 2, kind: .performance, kit: kit)
    precondition(rows.map(\.parameterName) == ["SMPL TUN", "FLTR FRQ", "DELAY FDB"] && rows.map(\.trackName) == ["SD", "SD", "FX"], "names, grouped by track, FX last")
    precondition(rows[0].base == 64 && rows[0].target == 88 && rows[0].display(rows[0].target) == "+24" && rows[0].changeText == "+24", "TUN 0 → +24")
    precondition(rows[1].target == 80 && rows[1].changeText == "−20" && rows[1].value(pressure: 0.5) == 90, "FRQ 100 − 20, half pressure = 90")
    precondition(rows[2].base == 40 && rows[2].target == 127, "FX FDB clamps at 127")
    let sceneRow = rytmMacroAssignments(scene, pad: 11, kind: .scene, kit: kit)[0]
    precondition(sceneRow.machine == "SD HARD" && sceneRow.parameterName == "SRC TUN" && sceneRow.change == 1 && sceneRow.value(pressure: 0) == 65, "scene = absolute value, SRC name from the machine")
    kit[RytmMacroLayout.currentScene] = 4
    precondition(rytmActiveScene(kit: kit) == 4 && rytmActiveScene(kit: Array(kit.prefix(0xA31))) == nil, "active scene @0x9D8, other sizes refused")
    put(.scene, 3, [0, 13, 0, 0])
    if case .unreadable = rytmMacroPool(kit: kit, kind: .scene) {} else { preconditionFailure("track 13 is refused, never shown") }
    precondition(rytmMacroPool(kit: Array(kit.prefix(0xA31)), kind: .scene) != .locks([]), "other kit versions are refused")
    // Id rule c → 0x1C + 2c matches every measured sound offset.
    precondition(rytmMacroSoundParameter(17, machine: nil)?.name == "FLTR SUS" && rytmMacroSoundParameter(31, machine: nil)?.name == "AMP VOL"
                 && rytmMacroSoundParameter(40, machine: nil)?.name == "LFO DEP" && rytmMacroSoundParameter(10, machine: nil)?.name == "SMPL SMP", "sound id → offset rule")
    return "PASS: Rytm SCNE/PERF pools @0x917/@0x842 decode, group by track, base → target, pressure scaling, active scene @0x9D8, bad layouts refused"
}
