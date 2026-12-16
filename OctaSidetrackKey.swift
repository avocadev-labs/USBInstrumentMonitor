import Cocoa

// The header key that opens the SIDETRACK app (avocadev-labs/Sidetrack), which shows the SIDETRACK Pi's page.

/// The separate SIDETRACK app on this Mac.
enum SidetrackApp {
    static let bundleID = "com.avocadev.sidetrack"
    /// Tells a fresh start to show its window; a running copy shows it when it is opened again.
    static let openWindowArgument = "--open-window"
    /// Where it is installed, nil when it isn't.
    static var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    /// Brings its window to the front, starting the app when needed.
    /// - Parameter failed: called on the main thread with the reason when it could not open.
    static func open(failed: @escaping (String) -> Void) {
        guard let url else { failed("SIDETRACK is not installed."); return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [openWindowArgument]
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            guard let error else { return }
            DispatchQueue.main.async { failed("SIDETRACK did not open: \(error.localizedDescription)") }
        }
    }
}

/// Left and right edge of page key `index` of `count`, centred in the panel.
func octaTabSlot(_ index: Int, of count: Int) -> ClosedRange<CGFloat> {
    let left = OctaMetrics.width / 2 - CGFloat(count) * 43 + 2 + CGFloat(index) * 86
    return left...(left + 82)
}

/// Left and right edge of the SIDETRACK key, against the right margin.
var octaSidetrackSlot: ClosedRange<CGFloat> {
    let right = OctaMetrics.width - OctaMetrics.margin
    return (right - 108)...right
}

extension LaneControls {
    func buildOctaSidetrackKey(in view: NSView) {
        let key = octaKey(title: "SIDETRACK", action: #selector(octaSidetrackClicked), family: .navigation)
        key.setButtonType(.momentaryPushIn)
        key.toolTip = "Open the SIDETRACK window: the sounds on the SIDETRACK Pi"
        view.addSubview(key)
        octaSidetrackKey = key
    }

    @objc func octaSidetrackClicked() {
        SidetrackApp.open { [weak self] reason in self?.status.stringValue = reason }
    }
}

func octaSidetrackKeySelfTest() -> String {
    let lastTab = octaTabSlot(3, of: 4)
    let fits = lastTab.upperBound < octaSidetrackSlot.lowerBound
        && octaSidetrackSlot.upperBound <= OctaMetrics.width - OctaMetrics.margin
    return (fits ? "PASS" : "FAIL") + " Octatrack header: SIDETRACK key clear of the page keys and inside the panel"
}
