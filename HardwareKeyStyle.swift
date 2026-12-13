import Cocoa

// Every visual property of the hardware keys and pads of the Elektron panels (Octatrack, Analog Rytm MKII) in one place.
// The drawing code (HardwareKeys.swift, RytmPanel.swift, RytmButtonArt.swift) reads these values and carries no numbers
// of its own, so a key's look changes here and nowhere else. The values are the panel's look as of Rytm.app
// CFBundleVersion 63; the button design pass (RYTM_BUTTONS.md) edits them one family at a time.

/// LED colours of the MKII transport keys (user's reference photo): green PLAY triangle, white STOP square, red REC ring.
let ledPlayGreen = NSColor(srgbRed: 0.22, green: 0.95, blue: 0.42, alpha: 1)
let ledStopWhite = NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 1)
let ledRecRed = NSColor(srgbRed: 1.0, green: 0.2, blue: 0.16, alpha: 1)

/// How much of an LED key is lit. Only real state picks a level; nothing animates on its own.
enum LEDLevel {
    /// LED off: printed legend only, no glow.
    case dark
    /// Available but not selected (a ready channel): legend and rim faintly tinted, no bloom.
    case edge
    /// Selected / active: legend glows and light leaks round the cap into the housing.
    case full
}

/// The families of hardware keys. Each has its own default lettering size and look; a key is made for one family by
/// `hardwareKey` / `styleHardwareKey` (HardwareKeys.swift).
enum HardwareKeyFamily: CaseIterable {
    /// Small function keys: page tabs, routing, WINDOW / REFRESH, ARM, INPUT MONITOR, SRC, Octatrack mode keys.
    case function
    /// PADS mode keys PLAY | MUTE | CHRO | SCNE | PERF (SCNE / PERF also report a long press, `RytmHoldKey`).
    case mode
    /// REC · PLAY · STOP: the sprite keys on the Rytm (RytmButtonArt), the drawn key with a symbol on the Octatrack.
    case transport
    /// Large navigation keys: PADS | SOUND | REC | MIXR, CUE, RECORD / STOP, MUTE / SOLO, routing pairs, T1–T8.
    case navigation
    /// The 12 velocity pads (`RytmPad`), drawn with layers from `HardwarePadLook`.
    case pad
    /// Small illuminated indicators: KBD, ?, GREY | BLACK, ECO | BALANCED | FULL.
    case indicator

    /// Default lettering size, snapped to the pixel font's steps by `panelFont`.
    var fontSize: CGFloat {
        switch self {
        case .function, .mode, .pad, .indicator: return 10
        case .transport, .navigation: return 15
        }
    }
    /// The look the family draws with. Every family shares the standard look until the design pass gives it its own.
    var look: HardwareKeyLook { .standard }
}

/// What a key shows right now, computed by the cell from the control's state; the look turns it into drawing.
struct HardwareKeyState: Equatable {
    var level: LEDLevel
    /// The mouse holds the key down.
    var pressed = false
    /// Unavailable (disabled control, unassigned channel): drawn fainter.
    var dim = false
    /// A long press has fired while the key is still down (`RytmHoldKey`). The standard look draws it like `pressed`.
    var held = false
    /// FUNC (⌥ on the Mac, standing for the machine's held key) is down. The standard look does not show it yet.
    var funcHeld = false
}

/// Drop shadow of a key cap.
struct HardwareKeyShadow: Equatable {
    var alpha: CGFloat, blur: CGFloat, offset: CGFloat
}

/// The look of a drawn LED key: a black housing recessed into the panel, a charcoal rubber cap in it, and an LED under
/// the cap whose light leaks round the cap into the housing. Pairs of values are (idle, pressed).
struct HardwareKeyLook {
    // Housing
    var housingInset: CGFloat = 1
    var housingColor = NSColor(white: 0.012, alpha: 1)
    /// The panel's upper lip shades the top of the recess: black of this alpha fading out at this fraction of the height.
    var housingShadeAlpha: CGFloat = 0.9, housingShadeEnd: CGFloat = 0.35
    /// The lower lip catches a little room light.
    var lowerLipInset: CGFloat = 0.5, lowerLipOffset: CGFloat = 0.6, lowerLipAlpha: CGFloat = 0.07, lowerLipWidth: CGFloat = 0.8

    // Cap geometry
    /// Gap between housing and cap: this fraction of the shorter side plus a fixed part; a held cap sinks and shrinks.
    var capInsetFraction: CGFloat = 0.03, capInsetBase: CGFloat = 2.2, capPressedInset: CGFloat = 0.4
    var capRise: CGFloat = 0.4, capSink: CGFloat = 1.2
    var capRadiusMin: CGFloat = 2, capRadiusShrink: CGFloat = 0.6
    var capColor = NSColor(white: 0.04, alpha: 1)
    var capShadow = HardwareKeyShadow(alpha: 0.85, blur: 2.5, offset: -1.5)
    var capShadowPressed = HardwareKeyShadow(alpha: 0.55, blur: 1, offset: -0.5)

    // LED light round the cap
    var ringInset: CGFloat = 1.2, ringRadiusShrink: CGFloat = 1
    var ringStrengthLit: CGFloat = 0.6, ringStrengthLitPressed: CGFloat = 0.45, ringStrengthEdge: CGFloat = 0.2
    /// Gradient of the uneven ring: brighter towards the lower right, like an LED sitting off-centre under the cap.
    var ringStops: [(alpha: CGFloat, location: CGFloat)] { [(0.3, 0), (0.85, 0.4), (0.5, 0.7), (1, 1)] }
    var ringAngle: CGFloat = -55
    /// Soft spill of a lit key up the housing walls.
    var spillAlpha: CGFloat = 0.6, spillBlur: CGFloat = 4, spillStrokeAlpha: CGFloat = 0.3, spillStrokeWidth: CGFloat = 1

    // Rubber cap surface
    var rubberTop: (idle: CGFloat, pressed: CGFloat) = (0.19, 0.13)
    var rubberMiddle: (idle: CGFloat, pressed: CGFloat) = (0.11, 0.09)
    var rubberBottom: CGFloat = 0.06
    var sheenAlpha: (idle: CGFloat, pressed: CGFloat) = (0.05, 0.02)
    var topLipInset: CGFloat = 0.7, topLipOffset: CGFloat = 0.5, topLipWidth: CGFloat = 0.8
    var topLipAlpha: (idle: CGFloat, pressed: CGFloat) = (0.15, 0.07)
    /// LED light diffusing through the rubber of a fully lit key, and the reflection along the cap's edges.
    var diffuseAlpha: CGFloat = 0.1, rimInset: CGFloat = 2.5, rimRadiusShrink: CGFloat = 2, rimStrength: CGFloat = 0.2
    var outlineAlpha: CGFloat = 0.9, outlineWidth: CGFloat = 0.8

    // Legend
    /// Printed grey legend of a dark key, and its fainter version on an unavailable key.
    var legendDark: CGFloat = 0.6, legendDarkDim: CGFloat = 0.32
    var legendEdgeAlpha: (normal: CGFloat, dim: CGFloat) = (0.6, 0.35)
    var bloomAlpha: CGFloat = 0.9, bloomBlur: CGFloat = 8, haloBlur: CGFloat = 2, coreWhiteBlend: CGFloat = 0.4

    // Cell geometry (HardwareKeyCell)
    var keyInset: CGFloat = 2, keyRadiusMax: CGFloat = 9, keyRadiusFraction: CGFloat = 0.22
    /// Square T1–T8 track keys.
    var trackKeyInset: CGFloat = 4, trackKeyRadiusFraction: CGFloat = 0.17, trackKeyFontSize: CGFloat = 20
    /// Symbol over the title (transport keys) and where symbol and title sit, as fractions of the face from its top.
    var symbolPointSize: CGFloat = 15, symbolWeight = NSFont.Weight.bold, symbolCentreY: CGFloat = 0.34, titleTopY: CGFloat = 0.6
    /// Small status LED in the top-right corner (sampler MON, a running take).
    var statusLEDSize: CGFloat = 6, statusLEDInsetX: CGFloat = 10, statusLEDInsetY: CGFloat = 4, statusLEDBlur: CGFloat = 4
    /// Tap Tempo: unlit square key with a metronome and its caption under it.
    var tapCaptionHeight: CGFloat = 14, tapCaptionGap: CGFloat = 2, tapRadiusFraction: CGFloat = 0.17, tapSymbolFraction: CGFloat = 0.34
    var tapCaptionColor = NSColor(white: 0.82, alpha: 1), tapCaptionFontSize: CGFloat = 10
    /// Segmented indicator keys (GREY | BLACK, ECO | BALANCED | FULL).
    var segmentRadius: CGFloat = 3, segmentGap: CGFloat = 4, segmentFontSize: CGFloat = 10

    // Sprite keys (RytmButtonArt)
    /// An unavailable sprite key is drawn at this fraction; the active ring's alpha when lit, lit and held, or edge-lit.
    var spriteDimFraction: CGFloat = 0.6
    var spriteRingAlpha: (lit: CGFloat, litPressed: CGFloat, edge: CGFloat) = (1, 0.8, 0.35)

    static let standard = HardwareKeyLook()

    /// The cap shadow for a state.
    func shadow(pressed: Bool) -> HardwareKeyShadow { pressed ? capShadowPressed : capShadow }
    /// Ring strength for a level and state; nil when the level shows no ring.
    func ringStrength(level: LEDLevel, pressed: Bool) -> CGFloat? {
        switch level {
        case .dark: return nil
        case .edge: return ringStrengthEdge
        case .full: return pressed ? ringStrengthLitPressed : ringStrengthLit
        }
    }
    /// Pick the idle or pressed value of a pair.
    func pick(_ pair: (idle: CGFloat, pressed: CGFloat), pressed: Bool) -> CGFloat { pressed ? pair.pressed : pair.idle }

}

/// Radial gradient of a pad light: colours (with alpha) and their stops, and the centre / edge points in unit coordinates.
struct HardwarePadGradient {
    var colors: [NSColor]
    var locations: [NSNumber]
    var start: CGPoint, end: CGPoint
}

/// The look of a Rytm pad (`RytmPad`): the rubber body, the LED shining up through it, the white flash when the track
/// plays, the boot light, the ring on the monitored voice and the dark overlay of an unpowered machine. Finish-dependent
/// colours (rubber tone, ring colour, caption) stay in `RytmPadMaterial`; LED colours in `RytmPadLED`.
struct HardwarePadLook {
    /// The pad body spans the pad square minus this inset on each side; the plain face (no sprites) sits this far inside it.
    var bodyInset: CGFloat = 2, plainFaceInset: CGFloat = 3
    /// LED colour over the face: the colour darkened towards black by this fraction, at this alpha times the LED level,
    /// and its halo escaping round the pad onto the panel.
    var ledDarken: CGFloat = 0.25, ledFillAlpha: CGFloat = 0.95, ledHaloRadius: CGFloat = 14, ledHaloOpacity: Float = 0.85
    /// The light itself: a hot centre (the top colour blended towards white) fading to the saturated edge.
    var ledHotWhite: CGFloat = 0.45, ledEdgeAlpha: CGFloat = 0.55
    var ledCore = HardwarePadGradient(colors: [], locations: [0, 0.38, 0.8, 1], start: CGPoint(x: 0.5, y: 0.55), end: CGPoint(x: 1.05, y: 1.1))
    /// White flash when the track plays: its halo and the radial glow over the pad.
    var flashHaloRadius: CGFloat = 14, flashHaloOpacity: Float = 0.7
    var flashGlow = HardwarePadGradient(colors: [NSColor(white: 1, alpha: 0.82), NSColor(white: 0.9, alpha: 0.55), NSColor(white: 0.8, alpha: 0.22)],
                                        locations: [], start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 1, y: 1))
    /// Animated flash length (easing out) and the plain on/off flash of ECO.
    var flashSeconds = 0.7, plainFlashSeconds = 0.12
    /// Boot sequence light: colour at this alpha, halo, and its white core.
    var bootAlpha: CGFloat = 0.92, bootHaloRadius: CGFloat = 12, bootHaloOpacity: Float = 0.9
    var bootCore = HardwarePadGradient(colors: [NSColor(white: 1, alpha: 1), NSColor(white: 1, alpha: 0.45), NSColor(white: 1, alpha: 0)],
                                       locations: [0, 0.45, 1], start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 1, y: 1))
    /// Outline of the CUE-monitored / inspected pad, just outside the body.
    var ringWidth: CGFloat = 1.5, ringOutset: CGFloat = 1
    /// Unplugged: black over the rubber at this alpha; the caption fades to this.
    var unpoweredAlpha: CGFloat = 0.45, unpoweredCaptionAlpha: CGFloat = 0.45
    var captionFontSize: CGFloat = 10, captionHeight: CGFloat = 16

    static let standard = HardwarePadLook()
}
