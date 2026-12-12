import Foundation

// Every parameter MIDI Follow can reach, as the firmware maps it by default (src/deluge/io/midi/midi_follow.cpp
// `initDefaultMappings`). Names are the tags of SETTINGS/MIDIFollow.XML `<cc_mappings>`; the table equals the file read from
// the connected Deluge (c1.3.0) on 2026-11-04, 81 entries. This is the one source the SYNTH and KIT controls take their CCs from.
// Not here because Follow can't reach them: oscillator / filter / FX types, patch cables, unison, arp mode (XML-only).

enum DelugeParamGroup: String, CaseIterable {
    case track = "TRACK", oscillators = "OSC", fm = "FM", filters = "FILTER", envelopes = "ENV", lfos = "LFO"
    case modFX = "MOD FX", delayReverb = "DELAY / REVERB", dynamics = "DYN / LO-FI", eq = "EQ", arp = "ARP / SEQ"
}

/// One MIDI Follow parameter: knob caption, `<cc_mappings>` tag, firmware default CC and its group.
struct DelugeSynthParam: Equatable {
    let caption: String
    let fileName: String
    let defaultCC: UInt8
    var group: DelugeParamGroup = .track

    /// The CC the Deluge maps to this parameter: its card file when read, else the firmware default.
    func cc(in config: DelugeFollowConfig?) -> UInt8 {
        guard let config else { return defaultCC }
        // A file that lists mappings but not this one means the user unmapped it.
        if config.ccByParam.isEmpty { return defaultCC }
        return config.ccByParam[fileName].map { UInt8($0) } ?? 0xFF
    }
}

enum DelugeFollowParams {
    private static func group(_ group: DelugeParamGroup, _ entries: [(String, String, UInt8)]) -> [DelugeSynthParam] {
        entries.map { DelugeSynthParam(caption: $0.0, fileName: $0.1, defaultCC: $0.2, group: group) }
    }
    private static func envelope(_ number: Int, _ ccs: [UInt8]) -> [(String, String, UInt8)] {
        zip(["ATTACK", "DECAY", "SUSTAIN", "RELEASE"], ccs).map { ("ENV\(number) \($0.0)", "env\(number)\($0.0.capitalized)", $0.1) }
    }

    static let all: [DelugeSynthParam] =
        group(.track, [("PITCH", "pitch", 3), ("PORTAMENTO", "portamento", 5), ("LEVEL", "volumePostFX", 7), ("PAN", "pan", 10)])
        + group(.oscillators, [("OSC A PITCH", "oscAPitch", 12), ("OSC A LEVEL", "oscAVolume", 21), ("OSC A PW", "oscAPhaseWidth", 23),
                               ("OSC A WAVE", "oscAWavetablePosition", 25), ("OSC B PITCH", "oscBPitch", 13), ("OSC B LEVEL", "oscBVolume", 26),
                               ("OSC B PW", "oscBPhaseWidth", 28), ("OSC B WAVE", "oscBWavetablePosition", 30), ("NOISE", "noiseVolume", 41),
                               ("WAVEFOLD", "waveFold", 19)])
        + group(.fm, [("FM MOD 1", "modulator1Volume", 54), ("MOD 1 PITCH", "modulator1Pitch", 14), ("MOD 1 FDBK", "modulator1Feedback", 55),
                      ("FM MOD 2", "modulator2Volume", 56), ("MOD 2 PITCH", "modulator2Pitch", 15), ("MOD 2 FDBK", "modulator2Feedback", 57),
                      ("CAR 1 FDBK", "carrier1Feedback", 24), ("CAR 2 FDBK", "carrier2Feedback", 29)])
        + group(.filters, [("CUTOFF", "lpfFrequency", 74), ("RESONANCE", "lpfResonance", 71), ("LPF MORPH", "lpfMorph", 70),
                           ("HPF", "hpfFrequency", 81), ("HPF RES", "hpfResonance", 82), ("HPF MORPH", "hpfMorph", 83)])
        + group(.envelopes, envelope(1, [73, 75, 76, 72]) + envelope(2, [77, 78, 79, 80]) + envelope(3, [102, 103, 104, 105])
                + envelope(4, [106, 107, 108, 109]))
        + group(.lfos, [("LFO1 RATE", "lfo1Rate", 58), ("LFO2 RATE", "lfo2Rate", 59), ("LFO3 RATE", "lfo3Rate", 110), ("LFO4 RATE", "lfo4Rate", 111)])
        + group(.modFX, [("MODFX RATE", "modFXRate", 16), ("MODFX DEPTH", "modFXDepth", 93), ("MODFX FDBK", "modFXFeedback", 17),
                         ("MODFX OFFS", "modFXOffset", 18)])
        + group(.delayReverb, [("DELAY AMT", "delayFeedback", 52), ("DELAY TIME", "delayRate", 53), ("REVERB", "reverbAmount", 91)])
        + group(.dynamics, [("COMP THRESH", "compressorThreshold", 27), ("SC SHAPE", "compressorShape", 60),
                            ("SC LEVEL", "sidechainCompressorVolume", 61), ("BITCRUSH", "bitcrushAmount", 62),
                            ("DECIMATION", "sampleRateReduction", 63), ("STUTTER", "stutterRate", 20)])
        + group(.eq, [("BASS", "bass", 86), ("TREBLE", "treble", 87), ("BASS FREQ", "bassFreq", 84), ("TREBLE FREQ", "trebleFreq", 85)])
        + group(.arp, [("ARP RATE", "arpRate", 51), ("ARP GATE", "arpGate", 50), ("OCT SPREAD", "spreadOctave", 39),
                       ("GATE SPREAD", "spreadGate", 40), ("VEL SPREAD", "spreadVelocity", 37), ("RHYTHM", "rhythm", 42),
                       ("SEQ LENGTH", "sequenceLength", 43), ("CHORD POLY", "chordPolyphony", 44), ("RATCHETS", "ratchetAmount", 45),
                       ("NOTE PROB", "noteProbability", 46), ("BASS PROB", "bassProbability", 47), ("CHORD PROB", "chordProbability", 48),
                       ("RATCH PROB", "ratchetProbability", 49), ("REV PROB", "reverseProbability", 36),
                       ("SWAP PROB", "swapProbability", 112), ("GLIDE PROB", "glideProbability", 113)])

    private static let byFileName = Dictionary(uniqueKeysWithValues: all.map { ($0.fileName, $0) })

    /// The table entry for a `<cc_mappings>` tag; traps on a name not in the table (a typo in this app, not device data).
    static func named(_ fileName: String) -> DelugeSynthParam {
        guard let param = byFileName[fileName] else { preconditionFailure("no MIDI Follow parameter \(fileName)") }
        return param
    }
}

/// Table shape and lookups; returns one PASS line.
func delugeFollowParamsSelfTest() -> String {
    let all = DelugeFollowParams.all
    precondition(all.count == 81, "81 Follow parameters, as in the card's MIDIFollow.XML")
    precondition(Set(all.map(\.fileName)).count == all.count && Set(all.map(\.defaultCC)).count == all.count, "names and CCs unique")
    precondition(all.allSatisfy { $0.defaultCC <= 119 && ![89, 90].contains($0.defaultCC) }, "no mode CCs, 89/90 stay mute/solo")
    precondition(DelugeFollowParams.named("env3Sustain").defaultCC == 104 && DelugeFollowParams.named("env3Sustain").group == .envelopes)
    precondition(DelugeParamGroup.allCases.allSatisfy { group in all.contains { $0.group == group } }, "every group has parameters")
    return "PASS: Deluge MIDI Follow table: 81 params in 11 groups, unique names and CCs, card file names"
}
