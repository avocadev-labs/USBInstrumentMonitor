import Cocoa

/// The round knob badges of the Elektron machines, after Overbridge's app icons: a solid knob with two letters and an
/// indicator dot, AR for the Analog Rytm and OT for the Octatrack. The AR letters are traced from the user's artwork on
/// its 1536 × 1024 grid (y down); OT is drawn on the same cap line (450…573) with the same stroke weights, so the two
/// badges match. The letters are centred on the knob, so they can be scaled about its centre on their own.
enum MachineBadge {
    static let bounds = NSRect(x: 520, y: 266.5, width: 490, height: 490)
    /// The indicator dot near the rim at one o'clock, as on the Overbridge knobs.
    static let indicator = NSRect(x: 840, y: 333, width: 44, height: 44)

    enum Letters { case ar, ot }

    /// The letters for a machine's `preferred` name, or nil when it has no badge (the Deluge keeps its pixel logo).
    /// - Parameter machine: "rytm", "octa" or "deluge".
    /// - Returns: the badge letters, if any.
    static func letters(for machine: String) -> Letters? {
        switch machine {
        case "rytm": return .ar
        case "octa": return .ot
        default: return nil
        }
    }

    /// The whole badge as one even-odd path: the knob with the letters and the indicator dot cut out (menu-bar template).
    /// - Parameters:
    ///   - letters: which machine's letters sit on the knob.
    ///   - origin: where the knob's square top-left corner (520, 266.5) lands, in an unflipped view.
    ///   - scale: points per grid unit.
    /// - Returns: a path ready to fill.
    static func path(_ letters: Letters, topLeft origin: NSPoint, scale: CGFloat) -> NSBezierPath {
        let badge = NSBezierPath(ovalIn: rect(bounds, topLeft: origin, scale: scale))
        badge.windingRule = .evenOdd
        badge.append(NSBezierPath(ovalIn: rect(indicator, topLeft: origin, scale: scale)))
        badge.append(letterPath(letters, topLeft: origin, scale: scale))
        return badge
    }

    /// Only the letters, in the same frame as `path`, for drawing them in their own colour on a painted knob.
    /// - Parameters:
    ///   - letters: which machine's letters.
    ///   - origin: where the knob's square top-left corner lands, in an unflipped view.
    ///   - scale: points per grid unit.
    /// - Returns: an even-odd path whose counters stay open.
    static func letterPath(_ letters: Letters, topLeft origin: NSPoint, scale: CGFloat) -> NSBezierPath {
        let p = { (x: CGFloat, y: CGFloat) in NSPoint(x: origin.x + (x - bounds.minX) * scale, y: origin.y - (y - bounds.minY) * scale) }
        let r = { (x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) in
            rect(NSRect(x: x, y: y, width: width, height: height), topLeft: origin, scale: scale)
        }
        let glyphs = NSBezierPath()
        glyphs.windingRule = .evenOdd
        switch letters {
        case .ar: appendAR(to: glyphs, p)
        case .ot: appendOT(to: glyphs, r)
        }
        return glyphs
    }

    /// A grid rect (y down) in view coordinates.
    /// - Parameters:
    ///   - grid: the rect on the artwork grid.
    ///   - origin: where the knob's square top-left corner lands, in an unflipped view.
    ///   - scale: points per grid unit.
    /// - Returns: the rect in the view.
    static func rect(_ grid: NSRect, topLeft origin: NSPoint, scale: CGFloat) -> NSRect {
        NSRect(x: origin.x + (grid.minX - bounds.minX) * scale, y: origin.y - (grid.maxY - bounds.minY) * scale,
               width: grid.width * scale, height: grid.height * scale)
    }

    private static func appendPolygon(_ polygon: [(CGFloat, CGFloat)], to badge: NSBezierPath, _ p: (CGFloat, CGFloat) -> NSPoint) {
        for (index, point) in polygon.enumerated() {
            if index == 0 { badge.move(to: p(point.0, point.1)) } else { badge.line(to: p(point.0, point.1)) }
        }
        badge.close()
    }

    private static func appendAR(to badge: NSBezierPath, _ p: (CGFloat, CGFloat) -> NSPoint) {
        appendPolygon([(584, 573), (658, 450), (700, 450), (773, 573), (737, 573), (721, 543), (636, 543), (619, 573)], to: badge, p)
        appendPolygon([(652, 518), (678, 475), (705, 518)], to: badge, p)
        // R: stem, round bowl, diagonal leg; the counter is a rounded slot.
        badge.move(to: p(790, 573)); badge.line(to: p(790, 450)); badge.line(to: p(900, 450))
        badge.curve(to: p(946, 489), controlPoint1: p(928, 450), controlPoint2: p(946, 465))
        badge.curve(to: p(912, 528), controlPoint1: p(946, 512), controlPoint2: p(932, 526))
        badge.line(to: p(946, 573)); badge.line(to: p(908, 573)); badge.line(to: p(874, 528))
        badge.line(to: p(821, 528)); badge.line(to: p(821, 573)); badge.close()
        badge.move(to: p(821, 477)); badge.line(to: p(899, 477))
        badge.curve(to: p(899, 501), controlPoint1: p(917, 477), controlPoint2: p(917, 501))
        badge.line(to: p(821, 501)); badge.close()
    }

    /// O as a wide oval ring (32 thick at the sides, 26 at top and bottom like the R's bowl), T with a 26 bar and 32 stem.
    private static func appendOT(to badge: NSBezierPath, _ r: (CGFloat, CGFloat, CGFloat, CGFloat) -> NSRect) {
        badge.append(NSBezierPath(ovalIn: r(594, 450, 170, 123)))
        badge.append(NSBezierPath(ovalIn: r(626, 476, 106, 71)))
        badge.append(NSBezierPath(rect: r(786, 450, 150, 26)))
        badge.append(NSBezierPath(rect: r(845, 476, 32, 97)))
    }
}
