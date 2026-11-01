import Cocoa

// Renders the Octatrack and Rytm (Elektron mark) and DLG (Deluge mark) icons from the same marks the menu bar draws.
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

let elektron: (Int) -> Data = { side in
    renderIcon(side: side, background: { shape, body in
        NSGradient(starting: NSColor(white: 0.16, alpha: 1), ending: NSColor(white: 0.05, alpha: 1))?.draw(in: shape, angle: -90)
    }, mark: { body in
        let scale = body.width * 0.62 / ElektronLogo.bounds.width
        let size = NSSize(width: ElektronLogo.bounds.width * scale, height: ElektronLogo.bounds.height * scale)
        NSColor.white.setFill()
        ElektronLogo.path(topLeft: NSPoint(x: body.midX - size.width / 2, y: body.midY + size.height / 2), scale: scale).fill()
    })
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
for (name, draw) in [("Octatrack", elektron), ("Rytm", elektron), ("DLG", deluge)] {
    let set = output.appendingPathComponent("\(name).iconset")
    try? FileManager.default.removeItem(at: set)
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        try draw(points).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
        try draw(points * 2).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }
    try draw(1024).write(to: output.appendingPathComponent("\(name)-preview.png"))
}
