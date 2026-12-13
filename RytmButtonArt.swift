import Cocoa

// Analog Rytm MKII button artwork from the user's asset pack (`Buttons/`, shipped in Contents/Resources/Buttons): 256 × 256
// RGBA PNGs with the key or pad body on x 21–232 / y 24–227 of the canvas. The files are drawn exactly as delivered: never
// stretched (the canvas is always a square), cropped or recoloured on disk. Only the text-free sprites are used — the
// transport keys (play, stop, record: symbol only), the blank pad and the encoder; the pack's other sprites carry
// baked-in captions in a font that is not the panel's, so those keys stay drawn by `drawLEDKeyBody` (README.md › Buttons).
// Illumination stays the panel's: a lit key keeps its idle or pressed body and gets the pack's active ring plus its printed
// symbol re-lit in the key's own LED colour (green PLAY, white STOP, red REC); both masks come from the sprites at load.

/// One sprite family (idle, pressed, active) and the masks the panel lights.
final class RytmButtonArt {
    /// Side of every sprite, in pixels.
    static let canvas: CGFloat = 256
    /// Where the key / pad body sits on the canvas (top-left pixel coordinates), its corner radius, and the lighter pad
    /// face inside the moulded border where LED light shows.
    static let body = NSRect(x: 21, y: 24, width: 212, height: 204)
    static let bodyRadius: CGFloat = 16
    static let padFace = NSRect(x: 30, y: 32, width: 194, height: 188)
    static let padFaceRadius: CGFloat = 8
    /// The encoder sprite: cap circle (centre, radius) and where its position dot points at rest, in the flipped-view
    /// angle convention `RytmKnob` uses (270° = up); measured from the sprite.
    static let encoderCentre = NSPoint(x: 122, y: 118), encoderRadius: CGFloat = 101
    static let encoderRestAngle: CGFloat = 265.4

    let idle: NSImage
    let pressed: NSImage
    /// Light leaking round the cap (the active sprite minus the idle one), as a white mask; nil without an active sprite.
    let ring: NSImage?
    /// The printed symbol (near-white pixels of the idle sprite) as a white mask; nil for sprites without one.
    let legend: NSImage?
    private var tints: [String: NSImage] = [:]

    /// The bundled `Buttons` folder: the app's resources, or next to the bare binary (self-test, render harness).
    static var folder: URL? = MonitorHost.resourceBundle.url(forResource: "Buttons", withExtension: nil)
        ?? Bundle.main.executableURL.map { $0.deletingLastPathComponent().appendingPathComponent("Buttons") }
    private static var loaded: [String: RytmButtonArt] = [:]

    /// The sprite family `name` ("play", "stop", "record", "pad_01", "encoder"), loaded once; nil when the pack is not bundled.
    /// - Parameters: name: file prefix; legend: the idle sprite carries a printed symbol to re-light (transport keys).
    static func named(_ name: String, legend: Bool = false) -> RytmButtonArt? {
        if let art = loaded[name] { return art }
        guard let folder, let art = RytmButtonArt(folder: folder, name: name, hasLegend: legend) else { return nil }
        loaded[name] = art
        return art
    }

    private init?(folder: URL, name: String, hasLegend: Bool) {
        func sprite(_ state: String) -> NSImage? { NSImage(contentsOf: folder.appendingPathComponent("\(name)_\(state).png")) }
        guard let idle = sprite("idle") else { return nil }
        self.idle = idle
        pressed = sprite("pressed") ?? idle
        let idlePixels = Self.pixels(idle)
        ring = sprite("active").flatMap { active in
            guard let idlePixels, let activePixels = Self.pixels(active) else { return nil }
            return Self.mask { index in
                var difference = 0
                for channel in 0..<4 { difference = max(difference, abs(Int(activePixels[index * 4 + channel]) - Int(idlePixels[index * 4 + channel]))) }
                return UInt8(min(255, difference * 5 / 4))
            }
        }
        legend = hasLegend ? idlePixels.flatMap { pixels in
            Self.mask { index in
                guard pixels[index * 4 + 3] > 127 else { return 0 }
                let luminance = (Int(pixels[index * 4]) + Int(pixels[index * 4 + 1]) + Int(pixels[index * 4 + 2])) / 3
                return UInt8(min(255, max(0, (luminance - 90) * 255 / 130)))
            }
        } : nil
    }

    /// An empty premultiplied RGBA canvas-sized bitmap.
    private static func bitmap() -> NSBitmapImageRep? {
        let side = Int(canvas)
        return NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32)
    }
    /// `image` rasterised at canvas size: RGBA bytes, rows top-down.
    private static func pixels(_ image: NSImage) -> UnsafeMutablePointer<UInt8>? {
        guard let rep = bitmap(), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: canvas, height: canvas), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.bitmapData
    }
    /// A white image whose alpha at each pixel is `alpha(index)`.
    private static func mask(_ alpha: (Int) -> UInt8) -> NSImage? {
        guard let rep = bitmap(), let data = rep.bitmapData else { return nil }
        for index in 0..<Int(canvas * canvas) { let value = alpha(index); for channel in 0..<4 { data[index * 4 + channel] = value } }
        let image = NSImage(size: NSSize(width: canvas, height: canvas)); image.addRepresentation(rep)
        return image
    }
    /// `mask` filled with `colour`, rasterised once per colour.
    private func tinted(_ mask: NSImage, _ colour: NSColor) -> NSImage? {
        let key = "\(ObjectIdentifier(mask))/\(colour)"
        if let cached = tints[key] { return cached }
        guard let rep = Self.bitmap(), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let rect = NSRect(x: 0, y: 0, width: Self.canvas, height: Self.canvas)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        mask.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        colour.set(); rect.fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rect.size); image.addRepresentation(rep)
        tints[key] = image
        return image
    }

    // MARK: Geometry

    /// Body height for a body `width` points wide, keeping the sprite's 212 : 204 proportions.
    static func bodyHeight(forWidth width: CGFloat) -> CGFloat { width * body.height / body.width }
    static func cornerRadius(forWidth width: CGFloat) -> CGFloat { bodyRadius * width / body.width }
    /// Frame of the whole canvas (bottom-left coordinates) when the body occupies `bodyFrame`.
    static func canvasFrame(body bodyFrame: CGRect) -> CGRect {
        let scale = bodyFrame.width / body.width
        return CGRect(x: bodyFrame.minX - body.minX * scale, y: bodyFrame.minY - (canvas - body.maxY) * scale, width: canvas * scale, height: canvas * scale)
    }
    /// The pad's lighter face inside its border when the body occupies `bodyFrame` (bottom-left coordinates).
    static func faceFrame(body bodyFrame: CGRect) -> CGRect {
        let scale = bodyFrame.width / body.width
        return CGRect(x: bodyFrame.minX + (padFace.minX - body.minX) * scale, y: bodyFrame.minY + (body.maxY - padFace.maxY) * scale,
                      width: padFace.width * scale, height: padFace.height * scale)
    }

    // MARK: Drawing

    /// Draws a key into `rect`: the canvas as the largest centred square (aspect kept), the body on it.
    /// - Parameters:
    ///   - pressed: the key is held; the pressed sprite (sunken cap, drop shadow) replaces the idle one.
    ///   - color: the key's LED colour, used only while lit.
    ///   - level: `.full` lights the active ring and the symbol; `.edge` only tints the ring; `.dark` is the sprite as printed.
    ///   - dim: the key is unavailable; drawn fainter.
    ///   - flipped: the drawing view is flipped.
    ///   - look: ring alphas and the dim fraction (HardwareKeyStyle.swift).
    func drawKey(in rect: NSRect, pressed: Bool, color: NSColor, level: LEDLevel, dim: Bool, flipped: Bool, look: HardwareKeyLook = .standard) {
        let side = min(rect.width, rect.height)
        let canvas = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        func draw(_ image: NSImage?, fraction: CGFloat = 1) {
            image?.draw(in: canvas, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
        }
        draw(pressed ? self.pressed : idle, fraction: dim ? look.spriteDimFraction : 1)
        guard level != .dark else { return }
        if let ring {
            let alpha = level == .full ? (pressed ? look.spriteRingAlpha.litPressed : look.spriteRingAlpha.lit) : look.spriteRingAlpha.edge
            draw(tinted(ring, color.withAlphaComponent(alpha)))
        }
        if level == .full, let legend {
            drawLEDLegend(color: color, level: .full, dim: dim, look: look) { colour in draw(tinted(legend, colour)) }
        }
    }

    /// Draws the encoder cap filling the circle (`centre`, `radius`) of a flipped view, turned so its dot points at `angle`
    /// (degrees, 270 = up, as `RytmKnob` measures).
    func drawEncoder(centre: NSPoint, radius: CGFloat, angle: CGFloat?, fraction: CGFloat) {
        let scale = radius / Self.encoderRadius
        let side = Self.canvas * scale
        let canvas = NSRect(x: centre.x - Self.encoderCentre.x * scale, y: centre.y - Self.encoderCentre.y * scale, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        if let angle {
            let turn = NSAffineTransform()
            turn.translateX(by: centre.x, yBy: centre.y)
            turn.rotate(byDegrees: angle - Self.encoderRestAngle)
            turn.translateX(by: -centre.x, yBy: -centre.y)
            turn.concat()
        }
        idle.draw(in: canvas, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Sprite loading, mask derivation and geometry; returns one PASS line. Needs `Buttons/` next to the binary.
func rytmButtonArtSelfTest() -> String {
    precondition(RytmButtonArt.folder.map { FileManager.default.fileExists(atPath: $0.path) } == true, "Buttons/ not found next to the binary")
    for name in ["play", "stop", "record"] {
        guard let key = RytmButtonArt.named(name, legend: true) else { preconditionFailure("\(name) sprites missing") }
        precondition(key.ring != nil && key.legend != nil && key.pressed !== key.idle, "\(name): idle, pressed and active sprites with ring and symbol masks")
    }
    guard let pad = RytmButtonArt.named("pad_01"), let encoder = RytmButtonArt.named("encoder") else { preconditionFailure("pad / encoder sprites missing") }
    precondition(pad.legend == nil && pad.ring == nil && pad.pressed !== pad.idle, "pad: blank idle + pressed, nothing to re-light")
    precondition(encoder.pressed === encoder.idle && encoder.ring == nil, "encoder: idle only")
    let unit = RytmButtonArt.canvasFrame(body: CGRect(x: 21, y: 28, width: 212, height: 204))
    precondition(unit == CGRect(x: 0, y: 0, width: 256, height: 256), "body ↔ canvas mapping")
    precondition(RytmButtonArt.faceFrame(body: CGRect(x: 21, y: 28, width: 212, height: 204)) == CGRect(x: 30, y: 36, width: 194, height: 188), "pad face mapping")
    precondition(abs(RytmButtonArt.bodyHeight(forWidth: 84) - 80.83) < 0.01, "aspect kept")
    return "PASS: Rytm button art: transport / pad / encoder sprites bundled, ring + symbol masks derived, geometry maps body and face"
}

extension RytmButtonArt: HardwareKeyArt {}
