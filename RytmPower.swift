import Foundation

// Analog Rytm power model: when the virtual machine is on, and what its screen and pads show while it boots.
// Pure values only (no views, no MIDI), so the self-test can drive it with made-up times.

/// The panel's connection phase. MIDI and audio never wait on it: pads and transport work as soon as the port exists.
enum RytmPowerPhase: Equatable {
    /// Rytm MIDI absent: pads dark and disabled, screen shows RYTM OFFLINE.
    case offline
    /// Port seen, not yet stable long enough to count as a connection.
    case connecting
    /// Power-on sequence playing; pads already play.
    case booting
    case online
    /// Connection loss confirmed: power-off sequence, then `offline`.
    case disconnected

    /// The machine is there, so pad presses are sent.
    var playable: Bool { self == .booting || self == .online }
    /// Display name for the state readout.
    var name: String {
        switch self {
        case .offline: return "OFFLINE"
        case .connecting: return "CONNECTING"
        case .booting: return "BOOT"
        case .online: return "ONLINE"
        case .disconnected: return "DISCONNECTED"
        }
    }
}

/// OFFLINE → CONNECTING → BOOTING → ONLINE → DISCONNECTED → OFFLINE, fed with "is the Rytm MIDI port there" samples.
/// Debounced both ways, so a MIDI setup hiccup neither boots nor powers the panel off; driven by time, not by view redraws,
/// so opening the popover, switching between OCT and RYTM, or Refresh never replays a sequence.
struct RytmConnectionTracker {
    /// The port must stay present this long before the boot starts.
    static let confirmConnect = 0.3
    /// The port must stay missing this long before the power-off starts.
    static let confirmLoss = 1.5
    private(set) var phase = RytmPowerPhase.offline
    /// When `phase` began, in the caller's clock (seconds).
    private(set) var phaseStart = 0.0
    private var missingSince: Double?

    /// - Parameters:
    ///   - present: the Rytm MIDI destination exists right now.
    ///   - now: monotonic time in seconds.
    /// - Returns: true when the phase changed.
    @discardableResult mutating func update(present: Bool, now: Double) -> Bool {
        missingSince = present ? nil : (missingSince ?? now)
        let lost = missingSince.map { now - $0 >= Self.confirmLoss } ?? false
        let elapsed = now - phaseStart
        let next: RytmPowerPhase
        switch phase {
        case .offline: next = present ? .connecting : .offline
        case .connecting: next = !present ? .offline : elapsed >= Self.confirmConnect ? .booting : .connecting
        case .booting: next = lost ? .disconnected : elapsed >= RytmBoot.duration ? .online : .booting
        case .online: next = lost ? .disconnected : .online
        case .disconnected: next = elapsed >= RytmShutdown.duration ? .offline : .disconnected
        }
        guard next != phase else { return false }
        phase = next; phaseStart = now
        return true
    }
}

/// RGB light of one pad, 0…1 per channel; `core` is the extra white hot spot in the middle of the rubber.
struct RytmPadLight: Equatable {
    var red = 0.0, green = 0.0, blue = 0.0
    /// Overall LED level; 0 = unlit.
    var level = 0.0
    var core = 0.0
    static let off = RytmPadLight()
}

/// What the screen shows at one moment of the boot.
enum RytmBootScreen: Equatable {
    case dark
    /// Elektron mark wiping in from the bottom (`reveal` 0…1), OS version in the corner.
    case logo(reveal: Double)
    /// Title typed in from the left; `cursor` = characters shown (fractional = glitch column), the mark is eaten as it passes.
    case title(cursor: Double)
}

/// The OS 1.73 power-on of the grey Analog Rytm MKII, timed frame by frame from the owner's video (IMG_7461.MOV, 30 fps;
/// T = 0 is the first lit frame, 1.13 s into the clip):
/// - T 0.00 all pads red for one frame, T 0.03 amber for one frame, then dark (LED self-test).
/// - T 0.17 the Elektron mark wipes in bottom-up, "1.73" bottom right; held until T 1.20.
/// - T 1.20 "Analog Rytm MKII" types in from the left, about 62 ms a character, a noisy column at the cursor eats the mark.
/// - T 1.24 pad sweep, column by column, top to bottom: 9 5 1, 10 6 2, 11 7 3, 12 8 4, one pad every two frames.
///   Each pad: magenta, white peak, magenta with a white core, then a dim white glow that every pad holds.
/// - T 4.47 screen and pads off; T 4.67 the main screen.
enum RytmBoot {
    static let ledTestRed = 0.0...0.033
    static let ledTestAmber = 0.033...0.067
    static let logoStart = 0.17, logoWipe = 0.1
    static let titleStart = 1.20, secondsPerCharacter = 0.062
    static let sweepStart = 1.24, sweepStep = 1.0 / 15
    static let blankAt = 4.47
    static let duration = 4.67
    static let title = "Analog Rytm MKII"
    static let osVersion = "1.73"
    /// Zero-based tracks in the order their pads light: left column first, top (CH row) to bottom (BD row).
    static let sweepOrder = [8, 4, 0, 9, 5, 1, 10, 6, 2, 11, 7, 3]
    static let magenta = (red: 1.0, green: 0.2, blue: 0.95)
    static let idleWhite = (red: 0.86, green: 0.92, blue: 1.0)

    /// Light of `track`'s pad at `time` seconds into the boot.
    static func padLight(track: Int, at time: Double) -> RytmPadLight {
        if ledTestRed.contains(time) && time < ledTestRed.upperBound { return RytmPadLight(red: 1, green: 0.16, blue: 0.1, level: 0.9) }
        if ledTestAmber.contains(time) { return RytmPadLight(red: 1, green: 0.72, blue: 0.12, level: 1, core: 0.4) }
        guard time < blankAt, let slot = sweepOrder.firstIndex(of: track) else { return .off }
        let local = time - (sweepStart + Double(slot) * sweepStep)
        guard local >= 0 else { return .off }
        return sweepEnvelope(local)
    }

    /// One pad's envelope `local` seconds after its turn in the sweep.
    static func sweepEnvelope(_ local: Double) -> RytmPadLight {
        func mix(_ white: Double, level: Double, core: Double) -> RytmPadLight {
            RytmPadLight(red: magenta.red + (1 - magenta.red) * white, green: magenta.green + (1 - magenta.green) * white,
                         blue: magenta.blue + (1 - magenta.blue) * white, level: level, core: core)
        }
        func ramp(_ from: Double, _ to: Double) -> Double { min(max((local - from) / (to - from), 0), 1) }
        switch local {
        case ..<0.10: return mix(0, level: 0.35 + 0.65 * ramp(0, 0.10), core: 0.3 * ramp(0, 0.10))
        case ..<0.17: return mix(ramp(0.10, 0.17), level: 1, core: 0.3 + 0.7 * ramp(0.10, 0.17))
        case ..<0.40: return mix(1, level: 1, core: 1)
        case ..<0.65: return mix(1 - ramp(0.40, 0.65), level: 1, core: 1 - 0.3 * ramp(0.40, 0.65))
        case ..<1.05: return mix(0, level: 1 - 0.25 * ramp(0.65, 1.05), core: 0.7 - 0.55 * ramp(0.65, 1.05))
        case ..<1.30:
            let toWhite = ramp(1.05, 1.30)
            return RytmPadLight(red: magenta.red + (idleWhite.red - magenta.red) * toWhite,
                                green: magenta.green + (idleWhite.green - magenta.green) * toWhite,
                                blue: magenta.blue + (idleWhite.blue - magenta.blue) * toWhite,
                                level: 0.75 - 0.33 * toWhite, core: 0.15 * (1 - toWhite))
        default: return RytmPadLight(red: idleWhite.red, green: idleWhite.green, blue: idleWhite.blue, level: 0.42)
        }
    }

    /// Screen content at `time` seconds into the boot.
    static func screen(at time: Double) -> RytmBootScreen {
        if time < logoStart || time >= blankAt { return .dark }
        if time < titleStart { return .logo(reveal: min((time - logoStart) / logoWipe, 1)) }
        return .title(cursor: min((time - titleStart) / secondsPerCharacter, Double(title.count) + 1))
    }
}

/// Power-off on a confirmed disconnect: everything fades together, then the dark screen reads RYTM OFFLINE.
enum RytmShutdown {
    static let padFade = 0.5
    static let screenFade = 0.4
    static let offlineAppears = 0.7
    static let duration = 1.0

    /// Brightness 1…0 of whatever the pads and screen showed when the connection was lost.
    static func fade(at time: Double) -> Double { max(0, 1 - time / padFade) }
    /// Alpha of the RYTM OFFLINE text fading in on the dark screen.
    static func offlineAlpha(at time: Double) -> Double { min(max((time - offlineAppears) / (duration - offlineAppears), 0), 1) }
}

/// - Returns: a self-test line; traps on failure.
func rytmPowerSelfTest() -> String {
    var tracker = RytmConnectionTracker()
    precondition(tracker.phase == .offline)
    tracker.update(present: true, now: 10)
    precondition(tracker.phase == .connecting, "port seen")
    tracker.update(present: false, now: 10.1)
    precondition(tracker.phase == .offline, "a port that vanishes before confirmation never boots")
    tracker.update(present: true, now: 11); tracker.update(present: true, now: 11.4)
    precondition(tracker.phase == .booting, "stable port boots")
    tracker.update(present: true, now: 11.4 + RytmBoot.duration)
    precondition(tracker.phase == .online, "boot ends online")
    tracker.update(present: false, now: 20); tracker.update(present: true, now: 21); tracker.update(present: false, now: 21.5)
    tracker.update(present: false, now: 22.9)
    precondition(tracker.phase == .online, "MIDI hiccups shorter than the loss window are not a disconnect")
    tracker.update(present: false, now: 23.1)
    precondition(tracker.phase == .disconnected, "loss confirmed")
    precondition(!tracker.update(present: true, now: 23.5), "shutdown always completes")
    tracker.update(present: true, now: 24.2)
    precondition(tracker.phase == .offline)
    tracker.update(present: true, now: 24.25); tracker.update(present: true, now: 24.6)
    precondition(tracker.phase == .booting, "reconnect boots again")
    for _ in 0..<50 { precondition(!tracker.update(present: true, now: 24.7), "repeated samples (redraws, refresh) never restart the boot") }

    precondition(RytmBoot.sweepOrder.sorted() == Array(0..<12), "every pad lights once")
    let onsets = (0..<12).map { track in stride(from: 0.0, to: RytmBoot.blankAt, by: 1.0 / 120).first { $0 > 0.2 && RytmBoot.padLight(track: track, at: $0).level > 0 }! }
    precondition(RytmBoot.sweepOrder.map { onsets[$0] } == RytmBoot.sweepOrder.map { onsets[$0] }.sorted(), "sweep: 9 5 1, 10 6 2, 11 7 3, 12 8 4")
    precondition((0..<12).allSatisfy { RytmBoot.padLight(track: $0, at: 0.01).red == 1 && RytmBoot.padLight(track: $0, at: 0.05).green > 0.6 }, "red then amber LED test on all pads")
    precondition(RytmBoot.padLight(track: 8, at: 0.1) == .off, "dark between the LED test and the sweep")
    let peak = RytmBoot.padLight(track: 8, at: RytmBoot.sweepStart + 0.25)
    precondition(peak.red == 1 && peak.green == 1 && peak.blue == 1, "white peak")
    precondition(RytmBoot.padLight(track: 3, at: 4.2).level > 0.2 && RytmBoot.padLight(track: 3, at: RytmBoot.blankAt) == .off, "dim white hold, then off")
    precondition(RytmBoot.screen(at: 0.5) == .logo(reveal: 1) && RytmBoot.screen(at: 0.1) == .dark && RytmBoot.screen(at: 4.5) == .dark)
    if case .title(let cursor) = RytmBoot.screen(at: 3.0) { precondition(cursor >= Double(RytmBoot.title.count), "title typed before the hold") } else { preconditionFailure() }
    precondition(RytmShutdown.fade(at: 0) == 1 && RytmShutdown.fade(at: RytmShutdown.padFade) == 0 && RytmShutdown.offlineAlpha(at: RytmShutdown.duration) == 1)
    return "PASS: Rytm power: debounced OFFLINE→CONNECTING→BOOT→ONLINE→DISCONNECTED, OS 1.73 boot timeline from the video, shutdown fade"
}
