import Cocoa

// The two Analog Rytm MKII finishes, GREY and BLACK: one material palette per finish (panel, pads, lettering) and the
// GREY | BLACK switch under the panel title. GREY is the grey machine: flat matte aluminium chassis, light grey rubber
// pads, the same black keys as BLACK. Only the Rytm panel uses them; LED,
// mute, selection and transport colours are not part of a finish and never change with it. The choice is a Mac-only
// preference (UserDefaults `rytmFinish`), never sent to the machine.

enum RytmFinish: Int, CaseIterable {
    case grey, black
    static let defaultsKey = "rytmFinish"
    /// The chosen finish; GREY when nothing was chosen yet.
    static var current: RytmFinish {
        get { RytmFinish(rawValue: monitorDefaults.integer(forKey: defaultsKey)) ?? .grey }
        set { monitorDefaults.set(newValue.rawValue, forKey: defaultsKey) }
    }
    var title: String { ["GREY", "BLACK"][rawValue] }

    /// The reference panel colour: GREY #909195 (matte industrial grey, slightly cool), BLACK #2B2B2B.
    var panelBase: NSColor {
        switch self {
        case .grey: NSColor(srgbRed: 0x90 / 255.0, green: 0x91 / 255.0, blue: 0x95 / 255.0, alpha: 1)
        case .black: NSColor(srgbRed: 0x2B / 255.0, green: 0x2B / 255.0, blue: 0x2B / 255.0, alpha: 1)
        }
    }
    /// Top and bottom of a raised container (mixer strips): a little lighter than the panel, shading down (barely, on
    /// the matte GREY).
    var raisedTop: NSColor { mix(.white, 0.06) }
    var raisedBottom: NSColor { mix(.black, self == .grey ? 0.03 : 0.12) }
    /// Recessed areas cut into the panel.
    var recess: NSColor { mix(.black, self == .grey ? 0.14 : 0.25) }
    /// Light catching a raised edge, and the shadow under it: very soft on the matte GREY.
    var edgeHighlight: NSColor { NSColor(white: 1, alpha: self == .grey ? 0.14 : 0.09) }
    var edgeShadow: NSColor { NSColor(white: 0, alpha: self == .grey ? 0.16 : 0.35) }
    /// Hairline dividers between panel sections: a dark groove on GREY, a faint light line on BLACK.
    var divider: NSColor { self == .grey ? NSColor(white: 0, alpha: 0.16) : NSColor(white: 1, alpha: 0.08) }
    /// Printed lettering: near-black on GREY, off-white on BLACK.
    var ink: NSColor { self == .grey ? NSColor(white: 0.1, alpha: 1) : NSColor(white: 0.86, alpha: 1) }
    var inkSoft: NSColor { ink.withAlphaComponent(self == .grey ? 0.75 : 0.55) }
    /// The grey chassis is matte aluminium (fine tooth, soft edges, no shine); the black one stays a plain matte panel.
    var anodized: Bool { self == .grey }
    var pads: RytmPadMaterial { self == .grey ? .lightGrey : .darkGrey }
    /// System label colours follow this, so text set with `.labelColor` / `.secondaryLabelColor` turns dark on GREY.
    /// Screens and lists inside the panel stay `.darkAqua` in both finishes.
    var appearance: NSAppearance? { NSAppearance(named: self == .grey ? .aqua : .darkAqua) }

    private func mix(_ other: NSColor, _ fraction: CGFloat) -> NSColor { panelBase.blended(withFraction: fraction, of: other) ?? panelBase }
}

/// Unlit rubber of the 12 drum pads. The rubber itself is the MKII pad sprite (Buttons/pad_01_*.png, light grey as the grey
/// machine's); a finish only tones it. LED, flash and selection colours are not part of it and never change with it.
struct RytmPadMaterial {
    /// Black laid over the sprite, 0–1: nothing on GREY, most of it on BLACK (the black machine's dark rubber).
    let tone: Float
    /// Face and outline of the plain pad drawn when the sprites are not bundled.
    let face: NSColor, border: NSColor
    /// Outline of the CUE-monitored / inspected pad: has to read against the rubber.
    let ring: NSColor
    /// Track label under the pad (the editing track's label is red in both finishes).
    let caption: NSColor
    /// Strength of the white halo when a pad plays; light rubber needs more to show the flash.
    let flashHalo: Float
    /// Brightness of the unlit rubber as shown (sprite face #DADBDC under `tone`), for the finish self-test.
    var brightness: CGFloat { CGFloat(0xDA) / 255 * CGFloat(1 - tone) }

    /// BLACK: the sprite toned down to the dark rubber the panel always had.
    static let darkGrey = RytmPadMaterial(
        tone: 0.58, face: NSColor(white: 0.27, alpha: 1), border: NSColor(white: 0, alpha: 0.85),
        ring: NSColor(white: 1, alpha: 0.6), caption: .secondaryLabelColor, flashHalo: 0.7)
    /// GREY: the sprite as delivered, light silver-grey rubber around #DADADD.
    static let lightGrey = RytmPadMaterial(
        tone: 0, face: NSColor(srgbRed: 0xDA / 255.0, green: 0xDB / 255.0, blue: 0xDC / 255.0, alpha: 1),
        border: NSColor(srgbRed: 0x55 / 255.0, green: 0x57 / 255.0, blue: 0x5A / 255.0, alpha: 1),
        ring: NSColor(white: 0.08, alpha: 0.85), caption: RytmFinish.grey.inkSoft, flashHalo: 1)
}

/// GREY | BLACK: two small keys in the panel's hardware style; the chosen one is lit white. A key sinks while held and
/// the finish changes on release inside the same key, like the machine's own keys.
final class RytmFinishSwitch: NSView {
    static let size = NSSize(width: 116, height: 18)
    var finish = RytmFinish.grey { didSet { if finish != oldValue { needsDisplay = true; setAccessibilityValue(finish.title) } } }
    var onChoose: ((RytmFinish) -> Void)?
    private var pressed: RytmFinish?
    private var held: RytmFinish?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Rytm finish"); setAccessibilityValue(finish.title)
        toolTip = "Panel finish of this app's Rytm view (GREY or BLACK). Stored on this Mac only."
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func keyRect(_ key: RytmFinish) -> NSRect {
        let gap: CGFloat = 4, width = ((bounds.width - gap) / 2).rounded(.down)
        return NSRect(x: CGFloat(key.rawValue) * (width + gap), y: 0, width: width, height: bounds.height)
    }
    private func key(at event: NSEvent) -> RytmFinish? {
        let point = convert(event.locationInWindow, from: nil)
        return RytmFinish.allCases.first { keyRect($0).contains(point) }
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
        if let chosen, chosen != finish { onChoose?(chosen) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for key in RytmFinish.allCases {
            let level: LEDLevel = key == finish ? .full : .dark
            let face = drawLEDKeyBody(in: keyRect(key), radius: 3, color: rytmWhite, level: level, pressed: key == pressed, flipped: true)
            drawLEDLegend(color: rytmWhite, level: level, dim: false) { colour in
                let text = NSAttributedString(string: octaPixelText(key.title), attributes: [.font: octaFont(10), .foregroundColor: colour])
                let size = text.size()
                text.draw(at: NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2))
            }
        }
    }
}

/// Marks a view and everything inside it for redrawing (custom-drawn views read the finish when they draw).
func redrawSubtree(_ view: NSView) {
    view.needsDisplay = true
    view.subviews.forEach(redrawSubtree)
}

extension LaneControls {
    /// Adds the GREY | BLACK switch to the Rytm panel and paints the saved finish.
    func installRytmFinishSwitch(in view: NSView) {
        rytmFinishSwitch.onChoose = { [weak self] finish in self?.chooseRytmFinish(finish) }
        view.addSubview(rytmFinishSwitch)
        applyRytmFinish()
    }
    func chooseRytmFinish(_ finish: RytmFinish) {
        guard finish != RytmFinish.current else { return }
        RytmFinish.current = finish
        applyRytmFinish()
    }
    /// Repaints the Rytm panel (and a detached mixer window) in the current finish. Only colours change: no view is
    /// rebuilt or re-laid out, so the selected track, mutes, audio, clock, transport, MIDI and a running take carry on.
    func applyRytmFinish() {
        let finish = RytmFinish.current
        octaBackground.paint(finish)
        rytmPads.forEach { $0.applyFinish() }
        container?.appearance = finish.appearance
        for check in [clockToggle, startMachine] { (check.cell as? OctaCheckCell)?.titleColor = finish.ink }
        rytmFinishSwitch.finish = finish
        mixer?.applyFinish(finish)
        container.map(redrawSubtree)
    }
}

extension OctaPanelView {
    /// Panel colour, section grooves and (on GREY) the matte aluminium surface of `finish`.
    func paint(_ finish: RytmFinish) {
        baseColor = finish.panelBase
        dividerColor = finish.divider
        anodized = finish.anodized
    }
}

/// Finish colours, switch keys and the stored default; returns one PASS line.
func rytmFinishSelfTest() -> String {
    let saved = monitorDefaults.object(forKey: RytmFinish.defaultsKey)
    defer { monitorDefaults.set(saved, forKey: RytmFinish.defaultsKey) }
    monitorDefaults.removeObject(forKey: RytmFinish.defaultsKey)
    precondition(RytmFinish.current == .grey, "GREY when nothing was chosen")
    RytmFinish.current = .black
    precondition(RytmFinish.current == .black && monitorDefaults.integer(forKey: RytmFinish.defaultsKey) == 1, "the choice is stored")
    func hex(_ colour: NSColor) -> String {
        let c = colour.usingColorSpace(.sRGB)!
        return String(format: "%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
    precondition(hex(RytmFinish.grey.panelBase) == "909195" && hex(RytmFinish.black.panelBase) == "2B2B2B", "reference panel colours")
    for finish in RytmFinish.allCases {
        let base = finish.panelBase.usingColorSpace(.sRGB)!.brightnessComponent
        precondition(finish.raisedTop.usingColorSpace(.sRGB)!.brightnessComponent > base
                     && finish.recess.usingColorSpace(.sRGB)!.brightnessComponent < base, "\(finish.title): raised lighter, recess darker")
        let ink = finish.ink.usingColorSpace(.sRGB)!.brightnessComponent
        precondition(abs(ink - base) > 0.4, "\(finish.title): lettering contrasts with the panel")
        let pad = finish.pads.brightness
        precondition(finish == .grey ? pad > base + 0.2 : pad < 0.4, "\(finish.title): pads light on GREY, dark on BLACK")
    }
    let control = RytmFinishSwitch(frame: NSRect(origin: .zero, size: RytmFinishSwitch.size))
    precondition(!control.keyRect(.grey).intersects(control.keyRect(.black)) && control.bounds.contains(control.keyRect(.black)), "two separate keys")
    return "PASS: Rytm finish: GREY #909195 matte + light pads default / BLACK #2B2B2B stored locally, derived raised / recess / ink, GREY | BLACK keys"
}
