import Cocoa

/// The Elektron mark: a slanted frame whose lower-right half is filled, traced on a 15…124 × 14…91 grid (y down).
enum ElektronLogo {
    static let bounds = NSRect(x: 15, y: 14, width: 109, height: 77)
    static let outline: [(CGFloat, CGFloat)] = [(30, 14), (124, 14), (109, 91), (15, 91)]
    static let cutout: [(CGFloat, CGFloat)] = [(39, 22), (110, 22), (68, 65), (104, 65), (100, 82), (26, 82)]

    /// The mark as an even-odd path.
    /// - Parameters:
    ///   - origin: where the grid's top-left corner (15, 14) lands, in an unflipped view.
    ///   - scale: points per grid unit.
    /// - Returns: a path ready to fill.
    static func path(topLeft origin: NSPoint, scale: CGFloat) -> NSBezierPath {
        let mark = NSBezierPath()
        mark.windingRule = .evenOdd
        for polygon in [outline, cutout] {
            for (index, point) in polygon.enumerated() {
                let p = NSPoint(x: origin.x + (point.0 - bounds.minX) * scale, y: origin.y - (point.1 - bounds.minY) * scale)
                if index == 0 { mark.move(to: p) } else { mark.line(to: p) }
            }
            mark.close()
        }
        return mark
    }
}
