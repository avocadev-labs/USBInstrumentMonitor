import Foundation

// SOUND › SECTIONS: the Rytm's parameters regrouped into ten sections (see RYTM_SECTIONS.md). A section owns no parameter
// of its own: every control is an entry of the existing tables (RytmSamplerParams / RytmFXParams / RytmTrigParams), read
// and written through the one `RytmSamplerLink`, so the sections, the full SOUND pages, the plug-in and a future
// Max for Live controller all see the same device state.

/// Where a section's focused view lives: an existing SOUND page (and its block), or a PADS mode.
enum RytmSectionFocus: Equatable {
    case page(RytmSamplerPage, block: Int)
    case padMode(RytmPadMode)
}

/// One knob of a section: an existing parameter and whether it lives on the kit's FX track instead of the selected track.
struct RytmSectionControl: Equatable {
    let param: RytmParam
    var fxTrack = false
}

enum RytmSection: Int, CaseIterable {
    case soundKit, synth, sample, filter, filterEnvelope, amp, modulation, fx, performance, sequencer

    var title: String {
        ["SOUND · KIT", "SYNTH", "SAMPLE", "FILTER", "FILTER ENV", "AMP", "MODULATION", "FX", "PERFORMANCE", "SEQUENCER"][rawValue]
    }
    /// Stable name for stored state and the controller spec.
    var id: String {
        ["sound_kit", "synth", "sample", "filter", "filter_envelope", "amp", "modulation", "fx", "performance", "sequencer"][rawValue]
    }
    var focus: RytmSectionFocus {
        switch self {
        case .soundKit: return .page(.library, block: 0)
        case .synth: return .page(.src, block: 0)
        case .sample: return .page(.sample, block: 0)
        case .filter, .filterEnvelope: return .page(.filter, block: 0)
        case .amp: return .page(.amp, block: 0)
        case .modulation: return .page(.lfo, block: 0)
        case .fx: return .page(.fx, block: 0)
        case .performance: return .padMode(.performance)
        case .sequencer: return .page(.trig, block: 0)
        }
    }
    /// The section's knobs, at most eight; nil keeps an empty slot (unused SRC slots of a machine).
    /// - Parameters: machine: the track's machine (SYNTH); track: 0–11 (SEQUENCER's TRIG block depends on it).
    func controls(machine: RytmMachine?, track: Int) -> [RytmSectionControl?] {
        let onTrack = { (params: [RytmParam?]) in params.map { $0.map { RytmSectionControl(param: $0) } } }
        switch self {
        case .soundKit, .performance: return []
        case .synth: return onTrack(machine?.slots ?? [])
        case .sample: return onTrack(rytmSampleParams)
        case .filter: return onTrack(Array(rytmFilterParams[4...7]))
        case .filterEnvelope: return onTrack(Array(rytmFilterParams[0...3]))
        case .amp: return onTrack(["ATK", "HLD", "DEC", "OVR", "PAN", "VOL"].map { rytmAmpParam($0) })
        case .modulation: return onTrack(rytmLFOParams)
        case .fx:
            let sends = onTrack([rytmAmpParam("DEL"), rytmAmpParam("REV")])
            let returns = [("DELAY", "VOL"), ("REVERB", "VOL"), ("DIST", "AMT"), ("COMP", "THR"), ("COMP", "MIX"), ("COMP", "VOL")]
                .map { page, label in rytmFXParam(page: page, label: label).map { RytmSectionControl(param: $0, fxTrack: true) } }
            return sends + returns
        case .sequencer: return onTrack(rytmTrigPages(track: track).first?.params ?? [])
        }
    }
}

private func rytmAmpParam(_ label: String) -> RytmParam? { rytmAmpParams.first { $0.label == label } }
private func rytmFXParam(page: String, label: String) -> RytmParam? {
    rytmFXPages.first { $0.title == page }?.params.compactMap { $0 }.first { $0.label == label }
}

/// Which sections are open and which one has the keyboard focus, kept in the shared monitor defaults.
enum RytmSectionStore {
    static let defaultExpanded: Set<RytmSection> = [.synth, .filter, .amp]
    static var expanded: Set<RytmSection> {
        get {
            guard let raw = monitorDefaults.array(forKey: "rytmSectionsExpanded") as? [Int] else { return defaultExpanded }
            return Set(raw.compactMap(RytmSection.init(rawValue:)))
        }
        set { monitorDefaults.set(newValue.map(\.rawValue).sorted(), forKey: "rytmSectionsExpanded") }
    }
    static var selected: RytmSection {
        get { RytmSection(rawValue: monitorDefaults.integer(forKey: "rytmSectionSelected")) ?? .soundKit }
        set { monitorDefaults.set(newValue.rawValue, forKey: "rytmSectionSelected") }
    }
}

/// Controls a section may hand to an outside controller: only ones with a confirmed CC / NRPN and dump place.
private func rytmControllable(_ param: RytmParam) -> Bool { param.hasMIDI && param.verified && param.readable }

private func rytmControllerEntry(_ control: RytmSectionControl) -> [String: Any] {
    let param = control.param
    var entry: [String: Any] = ["label": param.label, "name": param.name, "cc": Int(param.cc), "nrpn": [Int(param.nrpnMSB), Int(param.nrpn)],
                                "fine": param.fine, "min": param.range.lowerBound, "max": param.range.upperBound,
                                "channel": control.fxTrack ? "fx" : "track"]
    // Three FX blocks label their level "VOL"; the block name tells them apart.
    if control.fxTrack, let page = rytmFXPages.first(where: { $0.params.contains(param) }) { entry["block"] = page.title }
    return entry
}

/// The contract a lightweight Max for Live controller per section builds on: the same parameters the panel sends, nothing
/// more. SYNTH depends on the track's machine, so it lists every machine's CC 16–23 map instead of fixed controls.
/// - Returns: one dictionary per section, JSON-serialisable.
func rytmSectionControllerSpec() -> [[String: Any]] {
    RytmSection.allCases.map { section in
        var entry: [String: Any] = ["id": section.id, "title": section.title]
        if section == .synth {
            entry["machines"] = Dictionary(uniqueKeysWithValues: rytmMachines.values.map { machine in
                (machine.name, machine.slots.compactMap { $0 }.filter(rytmControllable).map { rytmControllerEntry(RytmSectionControl(param: $0)) })
            })
        } else {
            entry["controls"] = section.controls(machine: nil, track: 0).compactMap { $0 }.filter { rytmControllable($0.param) }.map(rytmControllerEntry)
        }
        return entry
    }
}

/// `--rytm-sections-spec <file>`: writes `rytmSectionControllerSpec()` as JSON.
func rytmWriteSectionControllerSpec(to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: rytmSectionControllerSpec(), options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

/// Every control comes from the existing tables, each track sound parameter is in exactly one section, at most eight
/// knobs per section, and the controller spec never offers a locked parameter. Prints one PASS line.
func rytmSectionsSelfTest() -> String {
    precondition(RytmSection.allCases.count == 10 && Set(RytmSection.allCases.map(\.id)).count == 10)
    let machine = rytmMachines[0]
    let all = RytmSection.allCases.flatMap { $0.controls(machine: machine, track: 0).compactMap { $0 } }
    for section in RytmSection.allCases { precondition(section.controls(machine: machine, track: 0).count <= 8, "\(section.title): eight knobs at most") }
    let soundTables = rytmSampleParams + rytmFilterParams + rytmAmpParams + rytmLFOParams
    for param in soundTables {
        precondition(all.filter { !$0.fxTrack && $0.param == param }.count == 1, "\(param.name): in exactly one section")
    }
    let fxTable = rytmFXPages.flatMap(\.params).compactMap { $0 }
    precondition(all.filter(\.fxTrack).allSatisfy { fxTable.contains($0.param) }, "FX section uses the FX track table")
    precondition(RytmSection.synth.controls(machine: machine, track: 0).map { $0?.param } == machine?.slots, "SYNTH = the machine's SRC slots")
    precondition(RytmSection.sequencer.controls(machine: nil, track: 3).map { $0?.param } == rytmTrigPages(track: 3)[0].params)
    let spec = rytmSectionControllerSpec()
    let offered = spec.flatMap { ($0["controls"] as? [[String: Any]]) ?? [] }
    precondition(!offered.contains { ($0["name"] as? String) == "Delay Overdrive" }, "unconfirmed FX parameter stays out of the spec")
    precondition(!offered.contains { ($0["label"] as? String) == "PRB" }, "PRB has no CC: not offered")
    precondition((try? JSONSerialization.data(withJSONObject: spec)) != nil)
    return "PASS Rytm sections: 10 sections over the existing tables, \(offered.count) controller parameters + SYNTH per machine"
}
