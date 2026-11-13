import Cocoa
import UserNotifications

/// The menu-bar dot beside the AR mark: nothing while no Sidecar answers, green while it is fine, orange on a problem.
enum SidecarDot: Equatable { case none, ok, warning }

/// Pure rules for the dot and the alerts, fed one health judgement per poll.
/// A warning keeps the dot orange for `warningHoldSeconds` (an underrun burst lasts one poll), and the same kind of
/// warning alerts at most once per `alertCooldownSeconds` so a crackling stream does not flood Notification Center.
struct SidecarAlertRules {
    private(set) var dot = SidecarDot.none
    private var online = false
    private var lastWarningAt: TimeInterval = -.infinity
    private var lastAlertAt: [String: TimeInterval] = [:]

    /// Takes the latest health; returns the alert to post, if any.
    mutating func update(_ health: SidecarHealth, now: TimeInterval) -> String? {
        switch health {
        case .offline:
            dot = .none
            defer { online = false }
            return online ? "Sidecar disconnected: the Pi stopped answering" : nil
        case .ok:
            online = true
            dot = now - lastWarningAt < SidecarDefaults.warningHoldSeconds ? .warning : .ok
            return nil
        case .warning(let reason):
            online = true
            dot = .warning
            lastWarningAt = now
            // "Audio dropouts: 812 underruns…" and "…: 90 underruns…" are one kind of warning.
            let kind = String(reason.prefix { $0 != ":" })
            if now - (lastAlertAt[kind] ?? -.infinity) < SidecarDefaults.alertCooldownSeconds { return nil }
            lastAlertAt[kind] = now
            return reason
        }
    }
}

/// The one Sidecar link of the app: polls from launch (not only while SDCR is open), keeps the menu-bar dot and posts
/// macOS notifications. Started by `Monitor` only when the bundle shows the Rytm.
final class SidecarWatch: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SidecarWatch()
    let link = SidecarLink(defaults: monitorDefaults)
    private var rules = SidecarAlertRules()
    var dot: SidecarDot { rules.dot }
    private var asked = false

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(linkUpdated), name: SidecarLink.didUpdate, object: link)
        link.start()
    }

    @objc private func linkUpdated() {
        if let alert = rules.update(link.health, now: Date().timeIntervalSinceReferenceDate) { post(alert) }
    }

    /// Notification Center needs a real app bundle; the self-test binary has none.
    private func post(_ text: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        if !asked { asked = true; center.delegate = self; center.requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        let content = UNMutableNotificationContent()
        content.title = "Sidecar"
        content.body = text
        content.sound = .default
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// A menu-bar app counts as frontmost while its popover is open; show the banner anyway.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// "Sidecar OK" or the current warning, for the menu-bar tooltip; nil while no Sidecar answers.
    var tooltipText: String? {
        switch link.health {
        case .offline: return nil
        case .ok: return dot == .warning ? "Sidecar: recovered from a warning" : "Sidecar OK"
        case .warning(let reason): return "Sidecar: \(reason)"
        }
    }
}

/// `image` (a template menu-bar mark) with the Sidecar dot at its bottom right; unchanged when there is no dot.
func sidecarDotted(_ image: NSImage, _ dot: SidecarDot) -> NSImage {
    guard dot != .none else { return image }
    let size = NSSize(width: image.size.width + 4, height: image.size.height)
    let dotted = NSImage(size: size, flipped: false) { _ in
        // Drawn by hand, a template image loses its menu-bar tint: paint it in the label colour of the current appearance.
        let mark = NSRect(origin: .zero, size: image.size)
        image.draw(in: mark)
        NSColor.labelColor.set(); mark.fill(using: .sourceAtop)
        (dot == .ok ? NSColor.systemGreen : NSColor.systemOrange).setFill()
        NSBezierPath(ovalIn: NSRect(x: size.width - 6, y: 0.5, width: 5.5, height: 5.5)).fill()
        return true
    }
    dotted.isTemplate = false
    return dotted
}

/// Self-test for the dot and alert rules.
func sidecarAlertSelfTest() -> String {
    var rules = SidecarAlertRules()
    precondition(rules.update(.offline, now: 0) == nil && rules.dot == .none, "never seen: no dot, no alert")
    precondition(rules.update(.ok, now: 2) == nil && rules.dot == .ok, "healthy: green")
    precondition(rules.update(.warning("Audio dropouts: 90 underruns in the last poll"), now: 4) != nil && rules.dot == .warning, "burst alerts")
    precondition(rules.update(.ok, now: 6) == nil && rules.dot == .warning, "dot holds orange after a burst")
    precondition(rules.update(.warning("Audio dropouts: 812 underruns in the last poll"), now: 8) == nil, "same kind within cooldown: no second alert")
    precondition(rules.update(.warning("Pi is hot: 74 °C"), now: 10) != nil, "another kind alerts")
    precondition(rules.update(.ok, now: 10 + SidecarDefaults.warningHoldSeconds) == nil && rules.dot == .ok, "green again after the hold")
    precondition(rules.update(.warning("Audio dropouts: 60 underruns in the last poll"), now: 8 + SidecarDefaults.alertCooldownSeconds) != nil, "alerts again after the cooldown")
    precondition(rules.update(.offline, now: 1000) != nil && rules.dot == .none, "losing the Pi alerts once")
    precondition(rules.update(.offline, now: 1002) == nil, "still offline: quiet")
    return "PASS: Sidecar menu-bar dot + alerts (hold, per-kind cooldown, disconnect once)"
}
