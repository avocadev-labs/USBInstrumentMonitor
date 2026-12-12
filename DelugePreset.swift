import Foundation

// A Deluge synth preset (SYNTHS/*.XML, root <sound>) edited in place: only the settings the user changes are rewritten, every
// other byte of the file (arpeggiator, mod knobs, sample zones, patch cables) stays as it was — unlike regenerating the whole
// file (Deluge Synth Editor's approach), which drops what the editor doesn't model.
// The firmware reads a setting both as an attribute and as a child element, attributes first, so a child element wins
// (factory files carry both, e.g. <unison num="2"><num>4</num>): reads take the child, writes update every copy.
// Names, option strings and ranges are the firmware's (src/deluge/util/functions.cpp *ToString, filter_config.cpp,
// definitions_cxx.hpp); value scaling is gui/menu_item/value_scaling.cpp, so the numbers equal what the Deluge shows.

/// How a 32-bit parameter maps to the number the Deluge shows.
enum DelugePresetScale: Equatable {
    /// 0–50 (most parameters).
    case standard
    /// 0–50 over the positive half only (oscillator pulse width).
    case half
    /// −25 (left) … +25 (right).
    case pan
    /// −50 … +50 (patch cable amounts).
    case cable

    var range: ClosedRange<Int> {
        switch self {
        case .standard, .half: 0...50
        case .pan: -25...25
        case .cable: -50...50
        }
    }
    /// The number the Deluge shows for a stored value.
    func shown(_ stored: Int32) -> Int {
        let value = Int64(stored)
        return switch self {
        case .standard: Int(((value + 2_147_483_648) * 50 + 2_147_483_648) >> 32)
        case .half, .cable: Int((value * 100 + 2_147_483_648) >> 32)
        case .pan: Int((value * 50 + 2_147_483_648) >> 32)
        }
    }
    /// The value the Deluge stores for a shown number.
    func stored(_ shown: Int) -> Int32 {
        let value = max(range.lowerBound, min(range.upperBound, shown))
        if value == range.upperBound { return Int32.max }
        switch self {
        case .standard:
            return value == 0 ? Int32.min : Int32(truncatingIfNeeded: UInt32(value) &* 85_899_345 &- 2_147_483_648)
        case .half:
            return value == 0 ? 0 : Int32(truncatingIfNeeded: (UInt32(value) &* 85_899_345) >> 1)
        case .pan:
            return value == range.lowerBound ? Int32.min : Int32(value) * 42_949_672 * 2
        case .cable:
            return value == range.lowerBound ? Int32.min : Int32(value) * 42_949_672
        }
    }
}

enum DelugePresetKind: Equatable {
    /// One of the firmware's option strings, with the label shown for each.
    case choice([(value: String, label: String)])
    case param(DelugePresetScale)
    case integer(ClosedRange<Int>)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.choice(let a), .choice(let b)): a.map(\.value) == b.map(\.value)
        case (.param(let a), .param(let b)): a == b
        case (.integer(let a), .integer(let b)): a == b
        default: false
        }
    }
}

enum DelugePresetSection: String, CaseIterable {
    case sound = "SOUND", osc1 = "OSC 1", osc2 = "OSC 2", fm = "FM / NOISE", filter = "FILTER", envelopes = "ENVELOPES"
    case lfo = "LFO", fx = "FX", cables = "MOD CABLES"
}

/// One editable setting: where it lives under <sound> and how it is shown.
struct DelugePresetField: Equatable {
    let caption: String
    let section: DelugePresetSection
    /// Element path below <sound> ([] = <sound> itself).
    let path: [String]
    let name: String
    let kind: DelugePresetKind
    var id: String { (path + [name]).joined(separator: ".") }
}

enum DelugePresetFields {
    private static func options(_ values: [String]) -> DelugePresetKind { .choice(values.map { ($0, $0.uppercased()) }) }
    private static let onOff = DelugePresetKind.choice([("0", "OFF"), ("1", "ON")])
    /// Waveforms and audio inputs; sample, wavetable and DX7 need a file or patch, so they are kept but not offered.
    static let oscTypes = ["sine", "triangle", "square", "analogSquare", "saw", "analogSaw", "inLeft", "inRight", "inStereo"]
    static let lfoTypes = ["sine", "triangle", "square", "saw", "sah", "rwalk", "warbler"]
    static let modFXTypes = ["none", "flanger", "chorus", "StereoChorus", "phaser", "TapeWarble", "dimension", "grainFX"]

    private static func osc(_ number: Int, _ letter: String, _ section: DelugePresetSection) -> [DelugePresetField] {
        let element = "osc\(number)"
        var fields = [
            DelugePresetField(caption: "TYPE", section: section, path: [element], name: "type", kind: options(oscTypes)),
            DelugePresetField(caption: "TRANSPOSE", section: section, path: [element], name: "transpose", kind: .integer(-96...96)),
            DelugePresetField(caption: "CENTS", section: section, path: [element], name: "cents", kind: .integer(-50...50)),
            DelugePresetField(caption: "LEVEL", section: section, path: ["defaultParams"], name: "osc\(letter)Volume", kind: .param(.standard)),
            DelugePresetField(caption: "PULSE WIDTH", section: section, path: ["defaultParams"], name: "osc\(letter)PulseWidth", kind: .param(.half)),
            DelugePresetField(caption: "WAVE POS", section: section, path: ["defaultParams"], name: "osc\(letter)WavetablePosition",
                              kind: .param(.standard)),
        ]
        if number == 2 { fields.append(DelugePresetField(caption: "SYNC", section: section, path: [element], name: "oscillatorSync", kind: onOff)) }
        return fields
    }
    private static func param(_ caption: String, _ section: DelugePresetSection, _ name: String, _ path: [String] = ["defaultParams"],
                              _ scale: DelugePresetScale = .standard) -> DelugePresetField {
        DelugePresetField(caption: caption, section: section, path: path, name: name, kind: .param(scale))
    }

    static let all: [DelugePresetField] = {
        var fields: [DelugePresetField] = [
            DelugePresetField(caption: "SYNTH MODE", section: .sound, path: [], name: "mode",
                              kind: .choice([("subtractive", "SUBTRACTIVE"), ("fm", "FM"), ("ringmod", "RINGMOD")])),
            DelugePresetField(caption: "POLYPHONY", section: .sound, path: [], name: "polyphonic",
                              kind: options(["poly", "mono", "auto", "legato", "choke"])),
            DelugePresetField(caption: "TRANSPOSE", section: .sound, path: [], name: "transpose", kind: .integer(-96...96)),
            DelugePresetField(caption: "UNISON", section: .sound, path: ["unison"], name: "num", kind: .integer(1...8)),
            DelugePresetField(caption: "DETUNE", section: .sound, path: ["unison"], name: "detune", kind: .integer(0...50)),
            DelugePresetField(caption: "SPREAD", section: .sound, path: ["unison"], name: "spread", kind: .integer(0...50)),
            param("VOLUME", .sound, "volume"), param("PAN", .sound, "pan", ["defaultParams"], .pan), param("PORTAMENTO", .sound, "portamento"),
        ]
        fields += osc(1, "A", .osc1) + osc(2, "B", .osc2)
        fields += [param("NOISE", .fm, "noiseVolume"), param("MOD 1", .fm, "modulator1Amount"), param("MOD 1 FDBK", .fm, "modulator1Feedback"),
                   param("MOD 2", .fm, "modulator2Amount"), param("MOD 2 FDBK", .fm, "modulator2Feedback"),
                   param("CAR 1 FDBK", .fm, "carrier1Feedback"), param("CAR 2 FDBK", .fm, "carrier2Feedback")]
        fields += [
            DelugePresetField(caption: "LPF MODE", section: .filter, path: [], name: "lpfMode",
                              kind: options(["12dB", "24dB", "24dBDrive", "SVF_Band", "SVF_Notch", "Off"])),
            param("LPF FREQ", .filter, "lpfFrequency"), param("LPF RES", .filter, "lpfResonance"), param("LPF MORPH", .filter, "lpfMorph"),
            DelugePresetField(caption: "HPF MODE", section: .filter, path: [], name: "hpfMode",
                              kind: options(["HPLadder", "SVF_Band", "SVF_Notch", "Off"])),
            param("HPF FREQ", .filter, "hpfFrequency"), param("HPF RES", .filter, "hpfResonance"), param("HPF MORPH", .filter, "hpfMorph"),
            DelugePresetField(caption: "ROUTE", section: .filter, path: [], name: "filterRoute",
                              kind: .choice([("H2L", "HP › LP"), ("L2H", "LP › HP"), ("PARA", "PARALLEL")])),
        ]
        for envelope in 1...4 {
            fields += ["attack", "decay", "sustain", "release"].map {
                param("ENV\(envelope) \($0.prefix(3).uppercased())", .envelopes, $0, ["defaultParams", "envelope\(envelope)"])
            }
        }
        for lfo in 1...4 {
            fields += [DelugePresetField(caption: "LFO\(lfo) SHAPE", section: .lfo, path: ["lfo\(lfo)"], name: "type", kind: options(lfoTypes)),
                       param("LFO\(lfo) RATE", .lfo, "lfo\(lfo)Rate")]
        }
        fields += [
            DelugePresetField(caption: "MOD FX", section: .fx, path: [], name: "modFXType", kind: options(modFXTypes)),
            param("MODFX RATE", .fx, "modFXRate"), param("MODFX DEPTH", .fx, "modFXDepth"), param("MODFX FDBK", .fx, "modFXFeedback"),
            param("MODFX OFFS", .fx, "modFXOffset"), param("DELAY TIME", .fx, "delayRate"), param("DELAY AMT", .fx, "delayFeedback"),
            DelugePresetField(caption: "PING PONG", section: .fx, path: ["delay"], name: "pingPong", kind: onOff),
            DelugePresetField(caption: "ANALOG", section: .fx, path: ["delay"], name: "analog", kind: onOff),
            param("REVERB", .fx, "reverbAmount"), param("BITCRUSH", .fx, "bitCrush"), param("DECIMATION", .fx, "sampleRateReduction"),
            param("BASS", .fx, "bass", ["defaultParams", "equalizer"]), param("TREBLE", .fx, "treble", ["defaultParams", "equalizer"]),
        ]
        return fields
    }()
}

/// A patch cable as stored: source → destination, amount −50…+50.
struct DelugePatchCable: Equatable {
    let source: String
    let destination: String
    let amount: Int
}

/// Parses a stored number: "0x…" (32-bit two's complement) or decimal.
func parseDelugeNumber(_ text: String) -> Int32? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.lowercased().hasPrefix("0x") { return UInt32(trimmed.dropFirst(2), radix: 16).map { Int32(bitPattern: $0) } }
    return Int32(trimmed)
}
func formatDelugeHex(_ value: Int32) -> String { String(format: "0x%08X", UInt32(bitPattern: value)) }

/// One loaded preset. Values are read and written through the field table.
final class DelugePreset {
    private let document: XMLDocument
    private let sound: XMLElement
    /// Official-firmware 2.x files put <firmwareVersion> etc. beside <sound> (several roots, not well-formed XML): the text
    /// around <sound>…</sound> is kept verbatim here and only the sound element is parsed.
    private let outside: (before: Data, after: Data)?
    /// Fields changed since loading.
    private(set) var edited: Set<String> = []

    /// - Parameter data: the file as read; nil when it has no <sound> element (kits, songs).
    init?(data: Data) {
        if let document = try? XMLDocument(data: data, options: [.nodePreserveAll]), let root = document.rootElement() {
            guard root.name == "sound" else { return nil }
            self.document = document; sound = root; outside = nil
            return
        }
        guard let start = data.range(of: Data("<sound".utf8)), let end = data.range(of: Data("</sound>".utf8), options: .backwards),
              let document = try? XMLDocument(data: data[start.lowerBound..<end.upperBound], options: [.nodePreserveAll]),
              let root = document.rootElement(), root.name == "sound" else { return nil }
        self.document = document; sound = root
        outside = (data[..<start.lowerBound], data[end.upperBound...])
    }

    /// The setting as the firmware would read it: child element if present, else the attribute; nil when absent.
    func text(_ field: DelugePresetField) -> String? {
        guard let container = element(field.path, create: false) else { return nil }
        if let child = container.elements(forName: field.name).first { return child.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
        return container.attribute(forName: field.name)?.stringValue
    }
    /// The number to show for a param or integer field.
    func number(_ field: DelugePresetField) -> Int? {
        guard let text = text(field), let stored = parseDelugeNumber(text) else { return nil }
        if case .param(let scale) = field.kind { return scale.shown(stored) }
        return Int(stored)
    }

    func set(_ field: DelugePresetField, text value: String) {
        guard let container = element(field.path, create: true) else { return }
        var found = false
        if let attribute = container.attribute(forName: field.name) { attribute.stringValue = value; found = true }
        for child in container.elements(forName: field.name) { child.stringValue = value; found = true }
        if !found { container.addAttribute(XMLNode.attribute(withName: field.name, stringValue: value) as! XMLNode) }
        edited.insert(field.id)
    }
    func set(_ field: DelugePresetField, number value: Int) {
        switch field.kind {
        case .param(let scale): set(field, text: formatDelugeHex(scale.stored(value)))
        case .integer(let range): set(field, text: String(max(range.lowerBound, min(range.upperBound, value))))
        case .choice: break
        }
    }

    var cables: [DelugePatchCable] {
        guard let list = element(["defaultParams", "patchCables"], create: false) else { return [] }
        return list.elements(forName: "patchCable").compactMap { cable in
            func value(_ name: String) -> String? {
                cable.elements(forName: name).first?.stringValue ?? cable.attribute(forName: name)?.stringValue
            }
            guard let source = value("source"), let destination = value("destination") else { return nil }
            return DelugePatchCable(source: source, destination: destination,
                                    amount: value("amount").flatMap(parseDelugeNumber).map(DelugePresetScale.cable.shown) ?? 0)
        }
    }

    /// The file to write: the loaded one with only the edited settings changed.
    var data: Data {
        guard let outside else { return document.xmlData(options: [.nodePreserveAll]) }
        return outside.before + Data(sound.xmlString(options: [.nodePreserveAll]).utf8) + outside.after
    }

    private func element(_ path: [String], create: Bool) -> XMLElement? {
        var current = sound
        for name in path {
            if let next = current.elements(forName: name).first { current = next; continue }
            guard create else { return nil }
            let added = XMLElement(name: name)
            current.addChild(added)
            current = added
        }
        return current
    }
}

/// Scaling against firmware values, child-over-attribute reads, writes to every copy, untouched bytes; returns one PASS line.
func delugePresetSelfTest() -> String {
    let scale = DelugePresetScale.standard
    precondition(scale.shown(Int32.min) == 0 && scale.shown(Int32.max) == 50 && scale.shown(0) == 25, "0x80000000 / 0x7FFFFFFF / 0 = 0 / 50 / 25")
    precondition(scale.stored(50) == Int32.max && scale.stored(0) == Int32.min && formatDelugeHex(scale.stored(25)) == "0xFFFFFFE9",
                 "standard writes; 25 = 0xFFFFFFE9 as in factory presets")
    precondition((0...50).allSatisfy { scale.shown(scale.stored($0)) == $0 }, "standard round-trips")
    precondition((0...50).allSatisfy { DelugePresetScale.half.shown(DelugePresetScale.half.stored($0)) == $0 }, "pulse width round-trips")
    precondition((-25...25).allSatisfy { DelugePresetScale.pan.shown(DelugePresetScale.pan.stored($0)) == $0 }, "pan round-trips")
    precondition(DelugePresetScale.cable.shown(0x3FFF_FFE8) == 25, "factory cable 0x3FFFFFE8 = 25")
    precondition(parseDelugeNumber("0xE6666654") == Int32(bitPattern: 0xE666_6654) && formatDelugeHex(Int32.min) == "0x80000000")

    let xml = """
    <?xml version='1.0' encoding='UTF-8'?>
    <sound mode="subtractive" polyphonic="poly">
    \t<osc1 type="analogSaw" transpose="0" cents="0" /><unison num="2" detune="2"><num>4</num></unison>
    \t<lpfMode>24dB</lpfMode>
    \t<defaultParams oscBVolume="0x80000000"><oscBVolume>0x47AE1457</oscBVolume><lpfFrequency>0x10000000</lpfFrequency>
    \t\t<patchCables><patchCable><source>velocity</source><destination>volume</destination><amount>0x3FFFFFE8</amount></patchCable></patchCables>
    \t</defaultParams>
    \t<modKnobs><modKnob><controlsParam>pan</controlsParam></modKnob></modKnobs>
    </sound>
    """
    guard let preset = DelugePreset(data: Data(xml.utf8)) else { preconditionFailure("parses a <sound> file") }
    func field(_ id: String) -> DelugePresetField { DelugePresetFields.all.first { $0.id == id }! }
    precondition(preset.number(field("unison.num")) == 4, "child element wins over the attribute")
    precondition(preset.number(field("defaultParams.oscBVolume")) == DelugePresetScale.standard.shown(0x47AE_1457), "child hex wins")
    precondition(preset.text(field("lpfMode")) == "24dB" && preset.text(field("osc1.type")) == "analogSaw", "attribute or element")
    precondition(preset.cables == [DelugePatchCable(source: "velocity", destination: "volume", amount: 25)], "patch cables read")

    preset.set(field("unison.num"), number: 6)
    preset.set(field("defaultParams.oscBVolume"), number: 50)
    preset.set(field("lpfMode"), text: "SVF_Band")
    preset.set(field("lfo3.type"), text: "rwalk")
    let written = String(decoding: preset.data, as: UTF8.self)
    precondition(written.contains("num=\"6\"") && written.contains("<num>6</num>"), "every copy of unison written")
    precondition(written.contains("oscBVolume=\"0x7FFFFFFF\"") && written.contains("<oscBVolume>0x7FFFFFFF</oscBVolume>"), "both copies")
    // A new attribute may come out single-quoted; the firmware reads both (storage/Deserializer.cpp).
    precondition(written.contains("<lpfMode>SVF_Band</lpfMode>")
                 && DelugePreset(data: Data(written.utf8))?.text(field("lfo3.type")) == "rwalk", "element set, missing one added")
    precondition(written.contains("<modKnobs><modKnob><controlsParam>pan</controlsParam></modKnob></modKnobs>"), "unmodelled data kept")
    precondition(DelugePreset(data: Data(written.utf8))?.number(field("unison.num")) == 6, "re-reads")
    precondition(DelugePreset(data: Data("<kit></kit>".utf8)) == nil, "not a synth file")
    let official = "<?xml version=\"1.0\"?>\n<firmwareVersion>2.0.0</firmwareVersion>\n<sound><osc1><type>triangle</type></osc1></sound>\n"
    guard let split = DelugePreset(data: Data(official.utf8)) else { preconditionFailure("official 2.x layout parses") }
    split.set(field("osc1.type"), text: "saw")
    precondition(String(decoding: split.data, as: UTF8.self) == official.replacingOccurrences(of: "triangle", with: "saw"),
                 "text beside <sound> kept byte for byte")
    precondition(Set(DelugePresetFields.all.map(\.id)).count == DelugePresetFields.all.count, "field ids unique")
    return "PASS: Deluge preset editor: firmware value scaling, child-over-attribute reads, every copy written, rest kept"
}
