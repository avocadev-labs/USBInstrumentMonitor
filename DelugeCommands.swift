import Cocoa

// MIDI page: the Deluge's stock learnable global commands (definitions_cxx.hpp `GlobalMIDICommand`, run by
// playback_handler.cpp `tryGlobalMIDICommands`) as keys. Each key sends its own note on channel 16 — note on at press, off at
// release, so FILL and SHIFT are held like the real buttons. The Deluge stores what it learned in flash, so each command is
// taught once on the machine: open SETTINGS › MIDI › COMMANDS › <command> and press the key here (menu_item/midi/command.cpp
// learns the note that arrives while that menu is open). TRANSPOSE is left out: it takes a whole channel, not one note.

enum DelugeCommand: Int, CaseIterable {
    case restart, play, record, tap, loop, layer, undo, redo, fill, nextSong, shift

    static let channel = 16
    /// C-1 upwards, one note per command, away from the Follow channel's notes.
    var note: Int { rawValue }
    var title: String { ["RESTART", "PLAY", "RECORD", "TAP", "LOOP", "LAYER", "UNDO", "REDO", "FILL", "NEXT SONG", "SHIFT"][rawValue] }
    /// The command's name in SETTINGS › MIDI › COMMANDS.
    var menuName: String {
        ["PLAYBACK RESTART", "PLAY", "RECORD", "TAP TEMPO", "LOOP", "LAYERING LOOP", "UNDO", "REDO", "FILL", "NEXT SONG", "SHIFT"][rawValue]
    }
    /// Held while the key is down, like the machine's own button.
    var momentary: Bool { self == .fill || self == .shift }
}

/// MIDI page: one key per command, plus how to teach it to the Deluge.
final class DelugeCommandsSection: NSView {
    static let height: CGFloat = 250
    let link: DelugeFollowLink
    private let title = NSTextField(labelWithString: "")
    private let caption = NSTextField(wrappingLabelWithString: "")
    private(set) var keys: [DelugeNotePad] = []
    override var isFlipped: Bool { true }

    init(link: DelugeFollowLink) {
        self.link = link
        super.init(frame: .zero)
        title.attributedStringValue = NSAttributedString(string: "MIDI COMMANDS", attributes: [
            .font: delugeFont(10, weight: .bold), .foregroundColor: delugeCream.withAlphaComponent(0.6), .kern: 1.4])
        caption.font = delugeFont(10, weight: .regular); caption.textColor = delugeCream.withAlphaComponent(0.65)
        caption.stringValue = "Teach each key once: on the Deluge open SETTINGS › MIDI › COMMANDS › (the command), press the same "
            + "key here, then go back. The Deluge keeps it in its own memory; from then on the key works like its button. "
            + "Keys send notes on MIDI channel \(DelugeCommand.channel); FILL and SHIFT are held while pressed."
        keys = DelugeCommand.allCases.map { command in
            let key = DelugeNotePad(title: command.title, target: nil, action: nil)
            applyDelugePad(key, fontSize: 10).lightColor = command == .record ? delugeRed : delugeSignal
            key.note = command.note
            key.toolTip = "\(command.menuName) · note \(command.note) on ch \(DelugeCommand.channel). Learn it on the Deluge: "
                + "SETTINGS › MIDI › COMMANDS › \(command.menuName), then press this key."
            key.onPress = { [weak self] note in self?.link.note(note, on: true, channel: DelugeCommand.channel) }
            key.onRelease = { [weak self] note in self?.link.note(note, on: false, channel: DelugeCommand.channel) }
            return key
        }
        ([title, caption] + keys).forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 0, y: 0, width: 200, height: 14)
        let columns = 4, gap: CGFloat = 8, height: CGFloat = 44
        let width = ((bounds.width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        for (index, key) in keys.enumerated() {
            key.frame = NSRect(x: CGFloat(index % columns) * (width + gap), y: 24 + CGFloat(index / columns) * (height + gap),
                               width: width, height: height)
        }
        caption.frame = NSRect(x: 0, y: 24 + 3 * (height + gap) + 4, width: bounds.width, height: 54)
    }
}

/// One note per command, momentary keys, keys inside the section; returns one PASS line.
func delugeCommandsSelfTest() -> String {
    precondition(Set(DelugeCommand.allCases.map(\.note)).count == DelugeCommand.allCases.count, "one note per command")
    precondition(DelugeCommand.allCases.filter(\.momentary) == [.fill, .shift], "FILL and SHIFT are held")
    precondition(delugeNoteMessage(DelugeCommand.play.note, on: true, channel: DelugeCommand.channel) == [0x9F, 1, DelugeFollow.velocity],
                 "PLAY = note 1 on channel 16")
    let section = DelugeCommandsSection(link: DelugeFollowLink())
    section.frame = NSRect(x: 0, y: 0, width: 520, height: DelugeCommandsSection.height); section.layoutSubtreeIfNeeded()
    precondition(section.keys.count == 11 && section.subviews.allSatisfy { section.bounds.contains($0.frame) }, "keys inside the page")
    return "PASS: Deluge MIDI commands: 11 learnable commands, one note each on ch 16, FILL / SHIFT held"
}
