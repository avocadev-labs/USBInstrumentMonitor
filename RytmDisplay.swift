import Cocoa

/// Main-screen readout once the virtual Rytm is on.
struct RytmScreenStatus: Equatable {
    var bpm = "120.0"
    /// Machine transport: nil = not known yet.
    var playing: Bool?
    /// Stopped by the panel's pause; the next PLAY resumes.
    var paused = false
    /// Record mode the panel mirrors; shown in the title bar.
    var record = RytmRecordMode.off
    var clockOut = false
    /// Name of the last pad played from the Mac or reported by the Rytm.
    var lastPad: String?
}

/// What the screen draws.
enum RytmScreenContent: Equatable {
    case dark
    case offline(alpha: Double)
    case boot(RytmBootScreen)
    case status(RytmScreenStatus)
}

/// The Rytm's display in its black bezel, with the silkscreen above and below like on the grey MKII:
/// a dark pixel screen in pale blue-white for the boot, the main readout and RYTM OFFLINE.
final class RytmDisplayView: NSView {
    var content = RytmScreenContent.offline(alpha: 1) { didSet { if content != oldValue { needsDisplay = true } } }
    /// 0…1 dimming of the current content (power-off fade).
    var brightness = 1.0 { didSet { if brightness != oldValue { needsDisplay = true } } }
    private let ink = NSColor(srgbRed: 0.82, green: 0.9, blue: 1, alpha: 1)
    private let glass = NSColor(srgbRed: 0.035, green: 0.04, blue: 0.05, alpha: 1)

    /// The pixel screen inside the bezel, in view coordinates.
    var screenRect: NSRect { NSRect(x: 8, y: 26, width: bounds.width - 16, height: bounds.height - 44) }

    override func draw(_ dirtyRect: NSRect) {
        drawBezel()
        let screen = screenRect
        glass.setFill(); NSBezierPath(rect: screen).fill()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: screen).addClip()
        switch content {
        case .dark: break
        case .offline(let alpha): drawCentered("RYTM OFFLINE", size: 15, in: screen, alpha: 0.75 * alpha)
        case .boot(let boot): drawBoot(boot, in: screen)
        case .status(let status): drawStatus(status, in: screen)
        }
        drawScanlines(in: screen)
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0, alpha: 0.9).setStroke(); NSBezierPath(rect: screen.insetBy(dx: -0.5, dy: -0.5)).stroke()
    }

    /// Black bezel with the machine's own print: model line above the glass, name below it.
    private func drawBezel() {
        let bezel = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
        NSGradient(starting: NSColor(white: 0.1, alpha: 1), ending: NSColor(white: 0.03, alpha: 1))?.draw(in: bezel, angle: -90)
        NSColor(white: 1, alpha: 0.08).setStroke(); bezel.stroke()
        let caption = NSAttributedString(string: "8 Voice Analog Drum Computer & Sampler", attributes: [
            .font: NSFont.systemFont(ofSize: 7, weight: .medium), .foregroundColor: NSColor(white: 0.78, alpha: 1)])
        caption.draw(at: NSPoint(x: 10, y: bounds.height - 15))
        let name = NSMutableAttributedString(string: "Analog Rytm ", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor(white: 0.92, alpha: 1)])
        name.append(NSAttributedString(string: "MKII", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .light), .foregroundColor: NSColor(white: 0.92, alpha: 1)]))
        name.draw(at: NSPoint(x: 10, y: 6))
    }

    private func attributes(size: CGFloat, alpha: Double) -> [NSAttributedString.Key: Any] {
        let glow = NSShadow(); glow.shadowColor = ink.withAlphaComponent(0.55 * alpha * brightness); glow.shadowBlurRadius = 3; glow.shadowOffset = .zero
        return [.font: panelFont(size), .foregroundColor: ink.withAlphaComponent(alpha * brightness), .shadow: glow]
    }

    private func drawCentered(_ text: String, size: CGFloat, in rect: NSRect, alpha: Double) {
        let string = NSAttributedString(string: text, attributes: attributes(size: size, alpha: alpha))
        let measured = string.size()
        string.draw(at: NSPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2))
    }

    /// Title font: the largest pixel size whose full title fits the glass with the boot's left inset.
    private var titleSize: CGFloat {
        [20, 15].first { NSAttributedString(string: RytmBoot.title, attributes: [.font: panelFont($0)]).size().width <= screenRect.width * 0.86 } ?? 10
    }

    private func logoPath(in screen: NSRect) -> NSBezierPath {
        let scale = screen.height * 0.36 / ElektronLogo.bounds.height
        let width = ElektronLogo.bounds.width * scale
        return ElektronLogo.path(topLeft: NSPoint(x: screen.minX + screen.width * 0.56 - width / 2, y: screen.midY + ElektronLogo.bounds.height * scale / 2), scale: scale)
    }

    private func drawBoot(_ boot: RytmBootScreen, in screen: NSRect) {
        let logo = logoPath(in: screen)
        switch boot {
        case .dark: return
        case .logo(let reveal):
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: screen.minX, y: screen.minY, width: screen.width, height: logo.bounds.minY - screen.minY + logo.bounds.height * reveal)).addClip()
            ink.withAlphaComponent(brightness).setFill(); logo.fill()
            NSGraphicsContext.restoreGraphicsState()
            let small = attributes(size: 10, alpha: 0.9)
            let version = NSAttributedString(string: RytmBoot.osVersion, attributes: small)
            version.draw(at: NSPoint(x: screen.maxX - version.size().width - 4, y: screen.minY + 2))
            NSAttributedString(string: "G", attributes: small).draw(at: NSPoint(x: screen.minX + 4, y: screen.minY + 6))
        case .title(let cursor):
            let title = NSAttributedString(string: RytmBoot.title, attributes: attributes(size: titleSize, alpha: 1))
            let origin = NSPoint(x: screen.minX + screen.width * 0.07, y: screen.midY - title.size().height / 2)
            let shown = min(Int(cursor), RytmBoot.title.count)
            let edge = origin.x + NSAttributedString(string: String(RytmBoot.title.prefix(shown)), attributes: [.font: panelFont(titleSize)]).size().width
            let typing = shown < RytmBoot.title.count
            let glitchWidth: CGFloat = typing ? panelFont(titleSize).pointSize * 0.7 : 0
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: edge + glitchWidth, y: screen.minY, width: screen.maxX - edge, height: screen.height)).addClip()
            ink.withAlphaComponent(brightness).setFill(); logo.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: screen.minX, y: screen.minY, width: edge - screen.minX, height: screen.height)).addClip()
            title.draw(at: origin)
            NSGraphicsContext.restoreGraphicsState()
            if typing { drawGlitch(NSRect(x: edge, y: origin.y + 2, width: glitchWidth, height: title.size().height - 4), seed: Int(cursor * 7)) }
        }
    }

    /// The noisy column at the typing cursor: scattered pixels, the same pattern for the same frame.
    private func drawGlitch(_ rect: NSRect, seed: Int) {
        var state = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ 1)
        let pixel: CGFloat = 2
        ink.withAlphaComponent(0.85 * brightness).setFill()
        for row in 0..<Int(rect.height / pixel) {
            for column in 0..<Int(rect.width / pixel) {
                state = state &* 1_664_525 &+ 1_013_904_223
                if state >> 29 < 3 { NSRect(x: rect.minX + CGFloat(column) * pixel, y: rect.minY + CGFloat(row) * pixel, width: pixel, height: pixel).fill() }
            }
        }
    }

    /// Main readout: an inverted header like the machine's page title bar, the transport state, clock and the last pad.
    private func drawStatus(_ status: RytmScreenStatus, in screen: NSRect) {
        let bar = NSRect(x: screen.minX + 3, y: screen.maxY - 17, width: screen.width - 6, height: 14)
        ink.withAlphaComponent(brightness).setFill(); bar.fill()
        let inverted: [NSAttributedString.Key: Any] = [.font: panelFont(10), .foregroundColor: glass]
        NSAttributedString(string: status.record.label.map { "● \($0)" } ?? "RYTM MKII", attributes: inverted).draw(at: NSPoint(x: bar.minX + 3, y: bar.minY + 1))
        let bpm = NSAttributedString(string: "BPM:\(status.bpm)", attributes: inverted)
        bpm.draw(at: NSPoint(x: bar.maxX - bpm.size().width - 3, y: bar.minY + 1))
        let word = status.playing.map { $0 ? "PLAY" : status.paused ? "PAUSE" : "STOP" } ?? "READY"
        let big = NSAttributedString(string: word, attributes: attributes(size: 20, alpha: 1))
        let iconSize: CGFloat = 14
        let rowY = screen.midY - big.size().height / 2 + 4
        let total = iconSize + 8 + big.size().width
        let iconX = screen.midX - total / 2
        let icon = NSRect(x: iconX, y: rowY + (big.size().height - iconSize) / 2, width: iconSize, height: iconSize)
        ink.withAlphaComponent(brightness).setFill()
        if status.playing == true {
            let triangle = NSBezierPath(); triangle.move(to: NSPoint(x: icon.minX, y: icon.minY)); triangle.line(to: NSPoint(x: icon.maxX, y: icon.midY))
            triangle.line(to: NSPoint(x: icon.minX, y: icon.maxY)); triangle.close(); triangle.fill()
        } else if status.paused {
            let bar = icon.width * 0.32
            NSRect(x: icon.minX + 1.5, y: icon.minY + 1.5, width: bar, height: icon.height - 3).fill()
            NSRect(x: icon.maxX - 1.5 - bar, y: icon.minY + 1.5, width: bar, height: icon.height - 3).fill()
        } else { icon.insetBy(dx: 1.5, dy: 1.5).fill() }
        big.draw(at: NSPoint(x: icon.maxX + 8, y: rowY))
        let footer = attributes(size: 10, alpha: 0.8)
        NSAttributedString(string: status.clockOut ? "CLK OUT 24PPQN" : "CLK OUT OFF", attributes: footer).draw(at: NSPoint(x: screen.minX + 5, y: screen.minY + 3))
        if let pad = status.lastPad {
            let trig = NSAttributedString(string: "TRIG \(pad)", attributes: footer)
            trig.draw(at: NSPoint(x: screen.maxX - trig.size().width - 5, y: screen.minY + 3))
        }
    }

    /// Faint pixel rows over the glass, so it reads as a screen rather than a label.
    private func drawScanlines(in screen: NSRect) {
        NSColor(white: 0, alpha: 0.22).setFill()
        var y = screen.minY
        while y < screen.maxY { NSRect(x: screen.minX, y: y, width: screen.width, height: 0.5).fill(); y += 2 }
    }
}
