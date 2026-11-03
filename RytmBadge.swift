import Cocoa

/// The Analog Rytm "AR" badge: a pill outline around the letters A and R, traced from the user's artwork on its
/// 1536 × 1024 grid (pill 491…1046 × 392…631, y down).
enum RytmBadge {
    static let bounds = NSRect(x: 491, y: 392, width: 555, height: 239)
    static let stroke: CGFloat = 21
    static let outerRadius: CGFloat = 60

    /// The badge as an even-odd path.
    /// - Parameters:
    ///   - origin: where the grid's top-left corner (491, 392) lands, in an unflipped view.
    ///   - scale: points per grid unit.
    /// - Returns: a path ready to fill.
    static func path(topLeft origin: NSPoint, scale: CGFloat) -> NSBezierPath {
        let p = { (x: CGFloat, y: CGFloat) in NSPoint(x: origin.x + (x - bounds.minX) * scale, y: origin.y - (y - bounds.minY) * scale) }
        let badge = NSBezierPath()
        badge.windingRule = .evenOdd
        let outer = NSRect(x: origin.x, y: origin.y - bounds.height * scale, width: bounds.width * scale, height: bounds.height * scale)
        badge.append(NSBezierPath(roundedRect: outer, xRadius: outerRadius * scale, yRadius: outerRadius * scale))
        let inner = outer.insetBy(dx: stroke * scale, dy: stroke * scale)
        badge.append(NSBezierPath(roundedRect: inner, xRadius: (outerRadius - stroke) * scale, yRadius: (outerRadius - stroke) * scale))
        for polygon in [letterA, letterACounter] {
            for (index, point) in polygon.enumerated() {
                if index == 0 { badge.move(to: p(point.0, point.1)) } else { badge.line(to: p(point.0, point.1)) }
            }
            badge.close()
        }
        // R: stem, round bowl, diagonal leg; the counter is a rounded slot.
        badge.move(to: p(790, 573)); badge.line(to: p(790, 450)); badge.line(to: p(900, 450))
        badge.curve(to: p(946, 489), controlPoint1: p(928, 450), controlPoint2: p(946, 465))
        badge.curve(to: p(912, 528), controlPoint1: p(946, 512), controlPoint2: p(932, 526))
        badge.line(to: p(946, 573)); badge.line(to: p(908, 573)); badge.line(to: p(874, 528))
        badge.line(to: p(821, 528)); badge.line(to: p(821, 573)); badge.close()
        badge.move(to: p(821, 477)); badge.line(to: p(899, 477))
        badge.curve(to: p(899, 501), controlPoint1: p(917, 477), controlPoint2: p(917, 501))
        badge.line(to: p(821, 501)); badge.close()
        return badge
    }

    static let letterA: [(CGFloat, CGFloat)] = [(584, 573), (658, 450), (700, 450), (773, 573), (737, 573), (721, 543),
                                               (636, 543), (619, 573)]
    static let letterACounter: [(CGFloat, CGFloat)] = [(652, 518), (678, 475), (705, 518)]
}
