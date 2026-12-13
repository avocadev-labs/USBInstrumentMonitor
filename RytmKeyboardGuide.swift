import Cocoa

/// GUIDE tab of the ⌘K reference: the cheat sheet a player reads. It is built from the live bindings, never from a
/// hand-written list, so it cannot drift from what the keys do. Indexed actions (pads, trigs, banks, encoders) collapse
/// into one row, rows without a hardware path (class E) are dimmed, and the reference's search field filters it.
final class RytmKeyGuideView: NSView {
    enum Piece: Equatable { case cap(String), text(String), gap }
    struct Row: Equatable {
        var actionIDs: [String]
        var pieces: [Piece]
        var title: String
        var dimmed: Bool
    }
    struct Section: Equatable { var title: String; var rows: [Row] }

    /// Plain-language lines above the sections; hidden while a search narrows the guide.
    static let howItWorks = [
        "KBD key or ⌘J: keyboard capture on / off. With capture off only the ⌘ shortcuts work.",
        "Hold ⌥: the key names appear on the panel's controls.",
        "? key or ⌘K: this guide. Esc closes it. SHORTCUTS tab: double-click a row to change its key.",
        "Dimmed rows have no path to the Rytm's hardware; their keys are reserved so a later OS can fill them.",
    ]
    private static let gapWidth: CGFloat = 8, columnGap: CGFloat = 18, rowHeight: CGFloat = 20, capHeight: CGFloat = 16
    private static let capFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
    private static let titleFont = NSFont.systemFont(ofSize: 11), headingFont = panelFont(10)

    private(set) var sections: [Section] = []
    private var showsHowItWorks = true
    private var items: [Item] = []
    private var laidOutWidth: CGFloat = -1
    override var isFlipped: Bool { true }

    private enum Item {
        case heading(String, NSPoint)
        case text(String, NSPoint, NSFont, NSColor, maxWidth: CGFloat?)
        case cap(String, NSRect, dimmed: Bool)
    }

    // MARK: Rows from bindings

    /// Indexed actions shown as one row. `nil` = the action stands on its own.
    private static func family(_ action: RytmKeyAction) -> (key: String, title: String)? {
        switch action {
        case .pad: return ("pads", "Pads 1–12 (bottom row = pads 1–4, like the machine)")
        case .funcPad: return ("funcPads", "FUNC + pad (MUTE: preselect until FUNC is released · PLAY: fixed velocity)")
        case .selectTrack(let n) where n < 12: return ("tracks", "TRK + pad: select the track to edit")
        case .trig: return ("trigs", "Trigs 1–16 of the shown page")
        case .bank: return ("banks", "Bank A–H, then a trig = pattern (Program Change)")
        case .encoderSelect: return ("encoders", "Select encoder 1–8")
        default: return nil
        }
    }

    /// Sections in reference order, one row per action or family, from `bindings`; `query` keeps only matching rows.
    static func sections(bindings: [RytmKeyBinding], query: String) -> [Section] {
        struct Group { var title: String; var actions: [RytmKeyAction] }
        var order: [String] = [], groups: [String: [Group]] = [:], index: [String: Int] = [:]
        for action in RytmKeyAction.all {
            let section = action.section
            if groups[section] == nil { order.append(section); groups[section] = [] }
            let family = family(action)
            let key = section + "/" + (family?.key ?? action.id)
            if let position = index[key] { groups[section]![position].actions.append(action) }
            else { index[key] = groups[section]!.count; groups[section]!.append(Group(title: family?.title ?? action.title, actions: [action])) }
        }
        let needle = query.lowercased()
        return order.compactMap { section in
            let rows = groups[section]!.compactMap { group -> Row? in
                let bound = group.actions.flatMap { action in bindings.filter { $0.actionID == action.id } }
                guard !bound.isEmpty else { return nil }
                let pieces = group.actions.count > 1 ? familyPieces(bound) : singlePieces(bound)
                let row = Row(actionIDs: group.actions.map(\.id), pieces: pieces, title: group.title,
                              dimmed: group.actions.allSatisfy { RytmCapabilityRegistry.capability($0).kind == .unsupported })
                guard needle.isEmpty || row.searchText.contains(needle) else { return nil }
                return row
            }
            return rows.isEmpty ? nil : Section(title: section, rows: rows)
        }
    }

    /// "⇧Space", "` + F (hold)", two bindings joined by "or".
    private static func singlePieces(_ bindings: [RytmKeyBinding]) -> [Piece] {
        var pieces: [Piece] = []
        for binding in bindings {
            if !pieces.isEmpty { pieces.append(.text("or")) }
            let suffix = binding.gesture == .long ? "hold" : binding.gesture == .doubleTap ? "double-tap" : nil
            let caps = binding.title.replacingOccurrences(of: " (\(suffix ?? ""))", with: "").components(separatedBy: " + ")
            pieces += caps.map(Piece.cap)
            if let suffix { pieces.append(.text(suffix)) }
        }
        return pieces
    }

    /// One shared hold cap, then the member keys with a gap every four.
    private static func familyPieces(_ bindings: [RytmKeyBinding]) -> [Piece] {
        let titles = bindings.filter { $0.gesture == .press }.map(\.title)
        let prefixes = Set(titles.map { $0.components(separatedBy: " + ").dropLast().joined(separator: " + ") })
        var pieces: [Piece] = []
        if prefixes.count == 1, let prefix = prefixes.first, !prefix.isEmpty { pieces += prefix.components(separatedBy: " + ").map(Piece.cap) + [.text("+")] }
        for (position, title) in titles.enumerated() {
            if position > 0, position % 4 == 0 { pieces.append(.gap) }
            pieces.append(.cap(prefixes.count == 1 ? title.components(separatedBy: " + ").last ?? title : title))
        }
        return pieces
    }

    // MARK: Layout

    /// Rebuilds the rows and fits the view's height to them at `width`.
    func reload(bindings: [RytmKeyBinding], query: String, width: CGFloat) {
        sections = Self.sections(bindings: bindings, query: query)
        showsHowItWorks = query.isEmpty
        laidOutWidth = -1
        fit(width: width)
    }
    /// Lays the sections out in two balanced columns and sets the frame height.
    func fit(width: CGFloat) {
        guard width > 0, width != laidOutWidth else { return }
        laidOutWidth = width
        items = []
        var y: CGFloat = 4
        if showsHowItWorks {
            for line in Self.howItWorks { items.append(.text(line, NSPoint(x: 0, y: y), Self.titleFont, .secondaryLabelColor, maxWidth: width)); y += 16 }
            y += 8
        }
        let columnWidth = (width - Self.columnGap) / 2
        var bottoms = [y, y]
        for section in sections {
            let column = bottoms[0] <= bottoms[1] ? 0 : 1
            let x = CGFloat(column) * (columnWidth + Self.columnGap)
            bottoms[column] = place(section, x: x, y: bottoms[column], width: columnWidth) + 10
        }
        setFrameSize(NSSize(width: width, height: max(bottoms[0], bottoms[1])))
        needsDisplay = true
    }
    /// Caps flow left to right and wrap at the column edge; the title follows on the same line when it fits, else indented below.
    private func place(_ section: Section, x: CGFloat, y start: CGFloat, width: CGFloat) -> CGFloat {
        var y = start
        items.append(.heading(section.title, NSPoint(x: x, y: y))); y += 18
        for row in section.rows {
            var capX = x
            for piece in row.pieces {
                let pieceWidth = Self.width(of: piece)
                if piece != .gap, capX > x, capX + pieceWidth > x + width { y += Self.rowHeight; capX = x }
                switch piece {
                case .gap: break
                case .text(let text): items.append(.text(text, NSPoint(x: capX, y: y + 2), Self.titleFont, .secondaryLabelColor, maxWidth: nil))
                case .cap(let cap): items.append(.cap(cap, NSRect(x: capX, y: y + 1, width: pieceWidth - 3, height: Self.capHeight), dimmed: row.dimmed))
                }
                capX += pieceWidth
            }
            if capX + 8 + Self.width(of: row.title, font: Self.titleFont) > x + width { y += Self.rowHeight; capX = x + 12 } else { capX += 8 }
            items.append(.text(row.title, NSPoint(x: capX, y: y + 2), Self.titleFont, row.dimmed ? .tertiaryLabelColor : .labelColor, maxWidth: x + width - capX))
            y += Self.rowHeight
        }
        return y
    }
    /// Horizontal room a piece takes, spacing included.
    private static func width(of piece: Piece) -> CGFloat {
        switch piece {
        case .gap: return gapWidth
        case .text(let text): return width(of: text, font: titleFont) + 4
        case .cap(let cap): return max(18, width(of: cap, font: capFont) + 10) + 3
        }
    }
    private static func width(of text: String, font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }

    override func draw(_ dirtyRect: NSRect) {
        fit(width: bounds.width)
        for item in items {
            switch item {
            case .heading(let text, let origin):
                (panelPixelText(text.uppercased()) as NSString).draw(at: origin, withAttributes: [.font: Self.headingFont, .foregroundColor: NSColor.secondaryLabelColor])
            case .text(let text, let origin, let font, let color, let maxWidth):
                guard let maxWidth else { (text as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: color]); continue }
                let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
                (text as NSString).draw(with: NSRect(x: origin.x, y: origin.y, width: maxWidth, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            case .cap(let text, let rect, let dimmed):
                let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
                NSColor(white: 0.22, alpha: dimmed ? 0.5 : 1).setFill(); path.fill()
                NSColor(white: 0.42, alpha: dimmed ? 0.5 : 1).setStroke(); path.lineWidth = 1; path.stroke()
                let label = NSAttributedString(string: text, attributes: [.font: Self.capFont, .foregroundColor: NSColor(white: 1, alpha: dimmed ? 0.4 : 0.95)])
                let size = label.size()
                label.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            }
        }
    }
}

private extension RytmKeyGuideView.Row {
    var searchText: String {
        (title + " " + pieces.map { piece -> String in
            if case .cap(let cap) = piece { return cap }
            if case .text(let text) = piece { return text }
            return ""
        }.joined(separator: " ")).lowercased()
    }
}
