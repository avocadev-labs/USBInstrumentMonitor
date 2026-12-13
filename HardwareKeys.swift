import Cocoa

// The hardware key components shared by the Octatrack and Analog Rytm panels: the drawn LED key, the key cell that
// NSButtons use, the segmented indicator keys, and the one factory that makes every key. All numbers and colours come
// from HardwareKeyStyle.swift; this file only knows how to draw them. MIDI, audio and device state never enter here:
// a key is lit by its owner through `setOctaLit` / `channelLight`, nothing else.

/// Lights a hardware key cell (Octatrack, Rytm or Deluge style); `setOctaLit` works through this.
protocol HardwareLitCell: AnyObject { var lit: Bool { get set } }

/// Lights or darkens a hardware key (`HardwareKeyCell`, `DelugePadCell`); redraws only on change because transport state is polled every 50 ms.
func setOctaLit(_ key: NSButton, _ on: Bool) {
    guard let cell = key.cell as? HardwareLitCell, cell.lit != on else { return }
    cell.lit = on; key.needsDisplay = true
}

/// Puts `cell` into `button`, keeping its title, target, action and tag.
/// - Parameters:
///   - button: an existing button; configure its type and state after this call.
///   - cell: the hardware-style cell to draw it with.
func applyOctaCell(_ button: NSButton, _ cell: NSButtonCell) {
    cell.title = button.title
    cell.target = button.target; cell.action = button.action
    let tag = button.tag
    button.cell = cell
    button.tag = tag
    button.focusRingType = .none
}

// MARK: - Factory

/// Gives `key` (an `NSButton` or a subclass such as `RytmHoldKey`) the hardware key cell of `family`.
/// - Parameters:
///   - key: the button; its title, target, action and tag are kept.
///   - family: the key family; sets the default lettering size and the look.
///   - light: LED colour when lit (orange on the Octatrack, white on the Rytm, red for mutes and record).
///   - fontSize: lettering size when it differs from the family's default.
///   - type: button type to set after the cell is in place; nil leaves the button's own.
/// - Returns: the same key.
@discardableResult
func styleHardwareKey<Key: NSButton>(_ key: Key, family: HardwareKeyFamily, light: NSColor, fontSize: CGFloat? = nil, type: NSButton.ButtonType? = nil) -> Key {
    let cell = HardwareKeyCell(family: family)
    cell.fontSize = fontSize ?? family.fontSize
    cell.lightColor = light
    applyOctaCell(key, cell)
    if let type { key.setButtonType(type) }
    return key
}

/// A new hardware key sending `action` to `target`. Every panel key is made here or by `styleHardwareKey`.
/// - Parameters: see `styleHardwareKey`; `tag` is the button's tag.
func hardwareKey(_ title: String, family: HardwareKeyFamily, light: NSColor, target: AnyObject?, action: Selector?,
                 tag: Int = 0, fontSize: CGFloat? = nil, type: NSButton.ButtonType? = nil) -> NSButton {
    let key = NSButton(title: title, target: target, action: action)
    key.tag = tag
    return styleHardwareKey(key, family: family, light: light, fontSize: fontSize, type: type)
}

// MARK: - Drawing

/// Fills the ring between `outer` and `inner` with `color`, brighter towards the lower right so the edge light looks uneven
/// like an LED sitting off-centre under the cap.
private func fillUnevenRing(outer: NSBezierPath, inner: NSBezierPath, color: NSColor, strength: CGFloat, look: HardwareKeyLook) {
    let ring = NSBezierPath()
    ring.append(outer); ring.append(inner.reversed); ring.windingRule = .evenOdd
    let stops = look.ringStops.map { (color.withAlphaComponent($0.alpha * strength), $0.location) }
    NSGradient(colorsAndLocations: stops[0], stops[1], stops[2], stops[3])?.draw(in: ring, angle: look.ringAngle)
}

/// Shared LED key of the Octatrack and Rytm panels, after the MKII transport keys: a black housing recessed into the panel,
/// a charcoal rubber cap sitting in it, and an LED under the cap whose light leaks round the cap into the housing.
/// Each machine passes its own colours; the body comes from `look`.
/// - Parameters:
///   - rect: the key's outer bounds, housing included.
///   - radius: corner radius of the housing.
///   - color: LED colour.
///   - level: how much of the key is lit.
///   - pressed: the key is held down; the cap sinks into the housing and its shadow shrinks.
///   - flipped: the drawing view is flipped.
///   - look: the visual properties (HardwareKeyStyle.swift).
/// - Returns: the cap's top face, where the legend goes.
@discardableResult func drawLEDKeyBody(in rect: NSRect, radius: CGFloat, color: NSColor, level: LEDLevel, pressed: Bool, flipped: Bool,
                                       look: HardwareKeyLook = .standard) -> NSRect {
    let down: CGFloat = flipped ? 1 : -1
    let housingRect = rect.insetBy(dx: look.housingInset, dy: look.housingInset)
    let housing = NSBezierPath(roundedRect: housingRect, xRadius: radius, yRadius: radius)
    look.housingColor.setFill(); housing.fill()
    NSGraphicsContext.saveGraphicsState()
    housing.addClip()
    // The panel's upper lip shades the top of the recess; the lower lip catches a little room light.
    NSGradient(colorsAndLocations: (NSColor(white: 0, alpha: look.housingShadeAlpha), 0), (NSColor(white: 0, alpha: 0), look.housingShadeEnd))?
        .draw(in: housingRect, angle: flipped ? 90 : -90)
    let lowerLip = NSBezierPath(roundedRect: housingRect.insetBy(dx: look.lowerLipInset, dy: look.lowerLipInset).offsetBy(dx: 0, dy: -down * look.lowerLipOffset),
                                xRadius: radius, yRadius: radius)
    NSColor(white: 1, alpha: look.lowerLipAlpha).setStroke(); lowerLip.lineWidth = look.lowerLipWidth; lowerLip.stroke()

    let inset = min(housingRect.width, housingRect.height) * look.capInsetFraction + look.capInsetBase
    let pressedInset = pressed ? look.capPressedInset : 0
    let face = housingRect.insetBy(dx: inset + pressedInset, dy: inset + pressedInset)
        .offsetBy(dx: 0, dy: pressed ? down * look.capSink : -down * look.capRise)
    let capRadius = max(look.capRadiusMin, radius - inset * look.capRadiusShrink)
    let cap = NSBezierPath(roundedRect: face, xRadius: capRadius, yRadius: capRadius)
    NSGraphicsContext.saveGraphicsState()
    let shadow = look.shadow(pressed: pressed)
    let drop = NSShadow(); drop.shadowColor = NSColor(white: 0, alpha: shadow.alpha)
    drop.shadowBlurRadius = shadow.blur; drop.shadowOffset = NSSize(width: 0, height: shadow.offset)  // shadow offsets ignore flipping
    drop.set(); look.capColor.setFill(); cap.fill()
    NSGraphicsContext.restoreGraphicsState()
    // LED light in the gap between cap and housing, then its soft spill up the housing walls.
    if let strength = look.ringStrength(level: level, pressed: pressed) {
        fillUnevenRing(outer: NSBezierPath(roundedRect: housingRect.insetBy(dx: look.ringInset, dy: look.ringInset),
                                           xRadius: radius - look.ringRadiusShrink, yRadius: radius - look.ringRadiusShrink),
                       inner: cap, color: color, strength: strength, look: look)
        if level == .full {
            NSGraphicsContext.saveGraphicsState()
            let spill = NSShadow(); spill.shadowColor = color.withAlphaComponent(look.spillAlpha); spill.shadowBlurRadius = look.spillBlur; spill.shadowOffset = .zero; spill.set()
            color.withAlphaComponent(look.spillStrokeAlpha).setStroke(); cap.lineWidth = look.spillStrokeWidth; cap.stroke()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    // Rubber cap: lighter where the room light falls on its top edge, almost black at the bottom; a held key sits in shadow.
    NSGradient(colorsAndLocations: (NSColor(white: look.pick(look.rubberTop, pressed: pressed), alpha: 1), 0),
               (NSColor(white: look.pick(look.rubberMiddle, pressed: pressed), alpha: 1), 0.5),
               (NSColor(white: look.rubberBottom, alpha: 1), 1))?.draw(in: cap, angle: flipped ? 90 : -90)
    NSGraphicsContext.saveGraphicsState()
    cap.addClip()
    let sheen = NSRect(x: face.minX, y: flipped ? face.minY : face.midY, width: face.width, height: face.height / 2)
    NSGradient(starting: NSColor(white: 1, alpha: look.pick(look.sheenAlpha, pressed: pressed)), ending: NSColor(white: 1, alpha: 0))?.draw(in: sheen, angle: flipped ? 90 : -90)
    let topLip = NSBezierPath(roundedRect: face.insetBy(dx: look.topLipInset, dy: look.topLipInset).offsetBy(dx: 0, dy: down * look.topLipOffset),
                              xRadius: capRadius, yRadius: capRadius)
    NSColor(white: 1, alpha: look.pick(look.topLipAlpha, pressed: pressed)).setStroke(); topLip.lineWidth = look.topLipWidth; topLip.stroke()
    if level == .full {
        // LED light diffusing through the rubber: a faint wash in the middle and a reflection along the cap's edges.
        NSGradient(starting: color.withAlphaComponent(look.diffuseAlpha), ending: color.withAlphaComponent(0))?.draw(in: cap, relativeCenterPosition: .zero)
        let rimRadius = max(1, capRadius - look.rimRadiusShrink)
        let rim = NSBezierPath(roundedRect: face.insetBy(dx: look.rimInset, dy: look.rimInset), xRadius: rimRadius, yRadius: rimRadius)
        fillUnevenRing(outer: cap, inner: rim, color: color, strength: look.rimStrength, look: look)
    }
    NSGraphicsContext.restoreGraphicsState()
    NSColor(white: 0, alpha: look.outlineAlpha).setStroke(); cap.lineWidth = look.outlineWidth; cap.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return face
}

/// Paints a key legend as LED light, or as the printed grey legend of a dark key.
/// - Parameters:
///   - color: LED colour.
///   - level: `.full` blooms with a white-hot core; `.edge` is a faint tint without bloom; `.dark` is the printed legend.
///   - dim: the key is unavailable (disabled, unassigned); its legend is fainter.
///   - look: the visual properties.
///   - paint: draws the legend (text and/or symbol) in the colour it is given.
func drawLEDLegend(color: NSColor, level: LEDLevel, dim: Bool, look: HardwareKeyLook = .standard, _ paint: (NSColor) -> Void) {
    switch level {
    case .dark: paint(NSColor(white: dim ? look.legendDarkDim : look.legendDark, alpha: 1))
    case .edge: paint(color.withAlphaComponent(dim ? look.legendEdgeAlpha.dim : look.legendEdgeAlpha.normal))
    case .full:
        NSGraphicsContext.saveGraphicsState()
        let bloom = NSShadow(); bloom.shadowColor = color.withAlphaComponent(look.bloomAlpha); bloom.shadowBlurRadius = look.bloomBlur; bloom.shadowOffset = .zero; bloom.set()
        paint(color)
        let halo = NSShadow(); halo.shadowColor = color; halo.shadowBlurRadius = look.haloBlur; halo.shadowOffset = .zero; halo.set()
        paint(color.blended(withFraction: look.coreWhiteBlend, of: .white) ?? color)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Draws an SF Symbol tinted in `colour`, centred on `center`.
private func drawTintedSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, colour: NSColor, center: NSPoint) {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) else { return }
    let tinted = NSImage(size: symbol.size, flipped: false) { rect in
        symbol.draw(in: rect); colour.set(); rect.fill(using: .sourceAtop); return true
    }
    let rect = NSRect(x: center.x - tinted.size.width / 2, y: center.y - tinted.size.height / 2, width: tinted.size.width, height: tinted.size.height)
    tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

// MARK: - Cells

/// Tap Tempo key: unlit black square key with a grey metronome; its caption sits under it on the panel.
final class HardwareTapKeyCell: NSButtonCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let look = HardwareKeyFamily.function.look
        let flipped = controlView.isFlipped
        let side = min(cellFrame.width, cellFrame.height - look.tapCaptionHeight)
        let square = NSRect(x: cellFrame.midX - side / 2, y: flipped ? cellFrame.minY : cellFrame.maxY - side, width: side, height: side)
        let face = drawLEDKeyBody(in: square, radius: side * look.tapRadiusFraction, color: .white, level: .dark, pressed: isHighlighted, flipped: flipped, look: look)
        drawLEDLegend(color: .white, level: .dark, dim: false, look: look) { colour in
            drawTintedSymbol("metronome", pointSize: side * look.tapSymbolFraction, weight: .regular, colour: colour, center: NSPoint(x: face.midX, y: face.midY))
        }
        let caption = NSAttributedString(string: panelPixelText(title), attributes: [.font: panelFont(look.tapCaptionFontSize), .foregroundColor: look.tapCaptionColor])
        let captionY = flipped ? square.maxY + look.tapCaptionGap : square.minY - look.tapCaptionGap - caption.size().height
        caption.draw(at: NSPoint(x: cellFrame.midX - caption.size().width / 2, y: captionY))
    }
}

/// A physical Elektron key drawn as the shared LED key (`drawLEDKeyBody`): lit keys glow in `lightColor`, dark keys show a grey legend.
final class HardwareKeyCell: NSButtonCell, HardwareLitCell {
    /// The family the key was made for; picks its look.
    let family: HardwareKeyFamily
    /// Lit by the panel's model (routing, mode keys) independently of the button's own state.
    var lit = false
    /// A long press fired while the key is down (`RytmHoldKey`); shown through `HardwareKeyState.held`.
    var held = false
    /// SF Symbol drawn above the title (transport keys).
    var symbolName: String?
    var fontSize: CGFloat
    /// Illumination of a lit key: orange on the Octatrack, white on the Rytm.
    var lightColor = octaOrange
    /// Square track keys (T1–T8) only: square LED key, legend in the `channelLight` colour.
    var isTrackKey = false
    /// Small status LED in the top-right corner (e.g. sampler MON); nil = no LED.
    var ledColor: NSColor?
    /// Sprite art drawn instead of `drawLEDKeyBody`, lit in `lightColor` (the Rytm transport keys' RytmButtonArt).
    var art: HardwareKeyArt?
    /// Channel and MIDI-track keys only: replaces `lit` / `lightColor` with the ready / audio / MIDI colours; nil = plain key.
    var channelLight: OctaChannelLight? {
        didSet {
            guard let light = channelLight else { return }
            lit = light.isSelected; lightColor = light.capColor
        }
    }

    init(family: HardwareKeyFamily) {
        self.family = family
        fontSize = family.fontSize
        super.init(textCell: "")
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// How lit this key is, from the panel's state only: channel keys follow their routing light, other keys `lit` or a latched state.
    var ledLevel: LEDLevel { channelLight?.ledLevel ?? (lit || state == .on ? .full : .dark) }
    /// Everything the look needs to draw the key right now.
    var visualState: HardwareKeyState {
        HardwareKeyState(level: ledLevel, pressed: isHighlighted, dim: channelLight == .unassigned || !isEnabled, held: held,
                         funcHeld: NSApp?.currentEvent?.modifierFlags.contains(.option) == true && isHighlighted)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let look = family.look
        let flipped = controlView.isFlipped
        let state = visualState
        if let art { return art.drawKey(in: cellFrame, pressed: state.pressed, color: lightColor, level: state.level, dim: state.dim, flipped: flipped, look: look) }
        if isTrackKey {
            let side = min(cellFrame.width, cellFrame.height) - look.trackKeyInset
            let square = NSRect(x: cellFrame.midX - side / 2, y: cellFrame.midY - side / 2, width: side, height: side)
            let face = drawLEDKeyBody(in: square, radius: side * look.trackKeyRadiusFraction, color: lightColor, level: state.level, pressed: state.pressed, flipped: flipped, look: look)
            return drawLabel(in: face, state: state, font: panelFont(look.trackKeyFontSize), flipped: flipped, look: look)
        }
        let radius = min(look.keyRadiusMax, cellFrame.height * look.keyRadiusFraction)
        let face = drawLEDKeyBody(in: cellFrame.insetBy(dx: look.keyInset, dy: look.keyInset), radius: radius, color: lightColor,
                                  level: state.level, pressed: state.pressed, flipped: flipped, look: look)
        if let led = ledColor {
            let dot = NSRect(x: face.maxX - look.statusLEDInsetX, y: flipped ? face.minY + look.statusLEDInsetY : face.maxY - look.statusLEDInsetX,
                             width: look.statusLEDSize, height: look.statusLEDSize)
            NSGraphicsContext.saveGraphicsState()
            let bloom = NSShadow(); bloom.shadowColor = led; bloom.shadowBlurRadius = look.statusLEDBlur; bloom.set()
            led.setFill(); NSBezierPath(ovalIn: dot).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        drawLabel(in: face, state: state, font: panelFont(fontSize), flipped: flipped, look: look)
    }

    /// The title (and transport symbol above it) as the key's LED legend.
    private func drawLabel(in face: NSRect, state: HardwareKeyState, font: NSFont, flipped: Bool, look: HardwareKeyLook) {
        let size = NSAttributedString(string: panelPixelText(title), attributes: [.font: font]).size()
        var textY = face.midY - size.height / 2
        var symbolCenter: NSPoint?
        if symbolName != nil {
            let iconMid = fractionPoint(in: face, 0.5, look.symbolCentreY, flipped: flipped)
            symbolCenter = iconMid
            let textTop = fractionPoint(in: face, 0.5, look.titleTopY, flipped: flipped).y
            textY = flipped ? textTop : textTop - size.height
        }
        drawLEDLegend(color: lightColor, level: state.level, dim: state.dim, look: look) { colour in
            if let name = symbolName, let center = symbolCenter { drawTintedSymbol(name, pointSize: look.symbolPointSize, weight: look.symbolWeight, colour: colour, center: center) }
            NSAttributedString(string: panelPixelText(title), attributes: [.font: font, .foregroundColor: colour])
                .draw(at: NSPoint(x: face.midX - size.width / 2, y: textY))
        }
    }
}

// MARK: - Segmented indicator keys

/// A row of equal LED keys acting as one radio group (GREY | BLACK, ECO | BALANCED | FULL): the chosen key is lit, a key
/// sinks while held and the choice changes on release inside the same key, like the machine's own keys. Subclasses set
/// `titles` in `init` and may decorate a legend (`drawLegend`).
class HardwareKeySegments: NSView {
    /// Key titles, left to right.
    var titles: [String] = []
    /// The lit key.
    var selectedIndex = 0 { didSet { if selectedIndex != oldValue { needsDisplay = true; setAccessibilityValue(titles[selectedIndex]) } } }
    /// Called with the index of a key released inside itself when it is not the lit one.
    var onChooseIndex: ((Int) -> Void)?
    var light = rytmWhite
    let look = HardwareKeyFamily.indicator.look
    private var pressed: Int?
    private var held: Int?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.radioGroup)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Frame of key `index`: equal widths with `segmentGap` between them, the full height.
    func keyRect(index: Int) -> NSRect {
        let gap = look.segmentGap, count = CGFloat(titles.count)
        let width = ((bounds.width - gap * (count - 1)) / count).rounded(.down)
        return NSRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: bounds.height)
    }
    private func key(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return titles.indices.first { keyRect(index: $0).contains(point) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { held = key(at: event); pressed = held; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) {
        let over = key(at: event) == held ? held : nil
        if over != pressed { pressed = over; needsDisplay = true }
    }
    override func mouseUp(with event: NSEvent) {
        let chosen = pressed
        pressed = nil; held = nil; needsDisplay = true
        if let chosen, chosen != selectedIndex { onChooseIndex?(chosen) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for index in titles.indices {
            let level: LEDLevel = index == selectedIndex ? .full : .dark
            let face = drawLEDKeyBody(in: keyRect(index: index), radius: look.segmentRadius, color: light, level: level, pressed: index == pressed, flipped: true, look: look)
            drawLEDLegend(color: light, level: level, dim: false, look: look) { colour in drawLegend(index, in: face, colour: colour) }
        }
    }
    /// The title of key `index` in the legend font and `colour`.
    func legendText(_ index: Int, colour: NSColor) -> NSAttributedString {
        NSAttributedString(string: panelPixelText(titles[index]), attributes: [.font: panelFont(look.segmentFontSize), .foregroundColor: colour])
    }
    /// Draws the legend of key `index` centred on its face; subclasses override to add a mark.
    func drawLegend(_ index: Int, in face: NSRect, colour: NSColor) {
        let text = legendText(index, colour: colour), size = text.size()
        text.draw(at: NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2))
    }
}

/// Sprite art a key can draw instead of the shared LED key body.
protocol HardwareKeyArt: AnyObject {
    /// Draws the key body and its light.
    /// - Parameters: `rect` the cell frame, `pressed`/`level`/`dim` its state, `color` the light, `flipped` the view's flip, `look` the panel look.
    func drawKey(in rect: NSRect, pressed: Bool, color: NSColor, level: LEDLevel, dim: Bool, flipped: Bool, look: HardwareKeyLook)
}

/// An `NSButton` subclass for the self-test: styling must keep the subclass.
private final class SelfTestKeySubclass: NSButton { let marker = true }

/// Families, factory, state and segmented keys; returns one PASS line.
func hardwareKeySelfTest() -> String {
    for family in HardwareKeyFamily.allCases {
        precondition(panelFont(family.fontSize).pointSize >= 10, "\(family): lettering size is a pixel-font step")
    }
    let key = hardwareKey("MUTE", family: .navigation, light: ledRecRed, target: nil, action: nil, tag: 7, type: .pushOnPushOff)
    guard let cell = key.cell as? HardwareKeyCell else { preconditionFailure("the factory installs HardwareKeyCell") }
    precondition(cell.family == .navigation && cell.fontSize == 15 && cell.lightColor == ledRecRed && key.tag == 7 && key.title == "MUTE", "family, light, size and tag kept")
    precondition(cell.visualState == HardwareKeyState(level: .dark), "a new key is dark, up and available")
    setOctaLit(key, true); precondition(cell.ledLevel == .full, "setOctaLit lights the key")
    key.isEnabled = false; precondition(cell.visualState.dim, "a disabled key is dim")
    let small = styleHardwareKey(SelfTestKeySubclass(title: "SCNE", target: nil, action: nil), family: .mode, light: rytmWhite, fontSize: 10)
    precondition((small.cell as? HardwareKeyCell)?.family == .mode && small.marker, "a subclass keeps its class and cell through styling")
    let segments = HardwareKeySegments(frame: NSRect(x: 0, y: 0, width: 116, height: 18))
    segments.titles = ["A", "B", "C"]
    let rects = segments.titles.indices.map(segments.keyRect(index:))
    precondition(!rects[0].intersects(rects[1]) && !rects[1].intersects(rects[2]) && segments.bounds.contains(rects[2]), "segment keys are separate and inside")
    return "PASS: Hardware keys: \(HardwareKeyFamily.allCases.count) families with one look, factory keeps class / tag / light, state from control, segmented keys laid out"
}
