import Cocoa

// Renders the Octatrack and Rytm (Overbridge-style knob) and DLG (Deluge mark) icons from the same marks the menu bar draws.
// Build: see package_apps.sh. Argument: output folder.

/// Draws one icon at `side` pixels: macOS body (824/1024, radius 0.2), background, mark.
func renderIcon(side: Int, background: (NSBezierPath, NSRect) -> Void, mark: (NSRect) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let unit = CGFloat(side) / 1024
    let body = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let shape = NSBezierPath(roundedRect: body, xRadius: 824 * 0.2 * unit, yRadius: 824 * 0.2 * unit)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.35); shadow.shadowBlurRadius = 20 * unit
    shadow.shadowOffset = NSSize(width: 0, height: -8 * unit); shadow.set()
    NSColor.black.setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    shape.addClip()
    background(shape, body)
    mark(body)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// Overbridge-style icon: light grey tile, a black knob with a faint inner ring, the machine's white letters and the
/// indicator dot (MachineBadge), so the app icon and the menu-bar knob are the same mark.
func overbridge(_ letters: MachineBadge.Letters) -> (Int) -> Data {
    { side in
        renderIcon(side: side, background: { shape, body in
            NSGradient(starting: NSColor(white: 0.93, alpha: 1), ending: NSColor(white: 0.74, alpha: 1))?.draw(in: shape, angle: -90)
            NSColor(white: 1, alpha: 0.7).setStroke()
            let rim = NSBezierPath(roundedRect: body.insetBy(dx: body.width * 0.006, dy: body.width * 0.006),
                                   xRadius: body.width * 0.194, yRadius: body.width * 0.194)
            rim.lineWidth = body.width * 0.008; rim.stroke()
        }, mark: { body in
            let diameter = body.width * 0.58
            let knob = NSRect(x: body.midX - diameter / 2, y: body.midY - diameter / 2, width: diameter, height: diameter)
            let knobScale = diameter / MachineBadge.bounds.width
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.45); shadow.shadowBlurRadius = diameter * 0.05
            shadow.shadowOffset = NSSize(width: 0, height: -diameter * 0.02); shadow.set()
            NSColor(white: 0.06, alpha: 1).setFill(); NSBezierPath(ovalIn: knob).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: NSColor(white: 0.22, alpha: 1), ending: NSColor(white: 0.03, alpha: 1))?
                .draw(in: NSBezierPath(ovalIn: knob.insetBy(dx: diameter * 0.015, dy: diameter * 0.015)), angle: -90)
            let ring = NSBezierPath(ovalIn: knob.insetBy(dx: diameter * 0.075, dy: diameter * 0.075))
            ring.lineWidth = diameter * 0.012
            NSColor(white: 0.32, alpha: 1).setStroke(); ring.stroke()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: MachineBadge.rect(MachineBadge.indicator, topLeft: NSPoint(x: knob.minX, y: knob.maxY), scale: knobScale)).fill()
            // Letters at ~42 % of the knob width, scaled about the knob centre (the glyphs are centred on it).
            let letterScale = knobScale * 0.57
            let half = MachineBadge.bounds.width / 2 * letterScale
            MachineBadge.letterPath(letters, topLeft: NSPoint(x: knob.midX - half, y: knob.midY + half), scale: letterScale).fill()
        })
    }
}

let deluge: (Int) -> Data = { side in
    renderIcon(side: side, background: { shape, body in
        // Red glow from the top right fading to black, as on the Deluge's own logo artwork.
        NSColor(srgbRed: 0.05, green: 0.02, blue: 0.03, alpha: 1).setFill(); body.fill()
        NSGradient(colors: [NSColor(srgbRed: 0.78, green: 0.06, blue: 0.20, alpha: 1), NSColor(srgbRed: 0.42, green: 0.03, blue: 0.10, alpha: 1),
                            NSColor(srgbRed: 0.05, green: 0.02, blue: 0.03, alpha: 0)])?
            .draw(fromCenter: NSPoint(x: body.maxX - body.width * 0.08, y: body.maxY - body.height * 0.08), radius: 0,
                  toCenter: NSPoint(x: body.maxX - body.width * 0.08, y: body.maxY - body.height * 0.08), radius: body.width * 1.25, options: [])
    }, mark: { body in
        let cell = (body.width * 0.62 / CGFloat(DelugeLogo.columns)).rounded()
        let size = NSSize(width: CGFloat(DelugeLogo.columns) * cell, height: CGFloat(DelugeLogo.rows.count) * cell)
        NSColor.white.setFill()
        DelugeLogo.fill(at: NSPoint(x: (body.midX - size.width / 2).rounded(), y: (body.midY - size.height / 2).rounded()), cell: cell)
    })
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
for (name, draw) in [("Octatrack", overbridge(.ot)), ("Rytm", overbridge(.ar)), ("DLG", deluge)] {
    let set = output.appendingPathComponent("\(name).iconset")
    try? FileManager.default.removeItem(at: set)
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        try draw(points).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
        try draw(points * 2).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }
    try draw(1024).write(to: output.appendingPathComponent("\(name)-preview.png"))
}
