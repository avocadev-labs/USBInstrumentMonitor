import Cocoa

// The Deluge's own OLED, mirrored over USB MIDI with the stock HID display sysex (DelugeFirmware src/deluge/hid/hid_sysex.cpp):
// `F0 00 21 7B 01 02 00 01 F7` asks for one full frame; the reply is `F0 00 21 7B 01 02 40 01 00 <RLE> F7`, 768 bytes once
// unpacked (util/pack.c `unpack_7to8_rle`): 6 pages × 128 columns, bit 0 of each byte = the page's top pixel.
// This is the only stock way to see what the machine shows, preset name included; it is pixels, never parsed into text.

enum DelugeScreen {
    static let width = 128
    static let height = 48
    static let frameBytes = width * height / 8
    static let request: [UInt8] = [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x02, 0x00, 0x01, 0xF7]
    /// Frames are asked for this often while the mirror is shown.
    static let pollInterval: TimeInterval = 0.2
    /// A frame older than this is drawn dimmed and labelled stale.
    static let staleAfter: TimeInterval = 1.5
}

/// Expands the firmware's 7-bit RLE (dense groups of 2–5 bytes with their high bits up front, or runs of one byte).
/// - Returns: the unpacked bytes, or nil for malformed input.
func unpackDelugeRLE(_ source: [UInt8]) -> [UInt8]? {
    var output: [UInt8] = []
    var index = 0
    while index + 1 < source.count {
        let first = Int(source[index]); index += 1
        if first < 64 {
            let (size, offset) = first < 4 ? (2, 0) : first < 12 ? (3, 4) : first < 28 ? (4, 12) : first < 60 ? (5, 28) : (0, 0)
            guard size > 0, index + size <= source.count else { return nil }
            let highBits = first - offset
            for bit in 0..<size { output.append(source[index + bit] & 0x7F | (highBits & (1 << bit) != 0 ? 0x80 : 0)) }
            index += size
        } else {
            var runLength = (first - 64) >> 1
            let high = (first - 64) & 1
            if runLength == 31 { runLength += Int(source[index]); index += 1 }
            guard index < source.count else { return nil }
            output += Array(repeating: UInt8(Int(source[index]) + 128 * high), count: runLength)
            index += 1
        }
    }
    return output
}

/// The frame inside a full-frame reply; nil for any other message or a frame of the wrong size.
func parseDelugeScreenFrame(_ message: [UInt8]) -> [UInt8]? {
    let header: [UInt8] = [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x02, 0x40, 0x01, 0x00]
    guard message.count > header.count, Array(message.prefix(header.count)) == header, message.last == 0xF7,
          let frame = unpackDelugeRLE(Array(message[header.count..<(message.count - 1)])), frame.count == DelugeScreen.frameBytes else { return nil }
    return frame
}

/// Asks for a frame every poll while `wanted()` and keeps the latest one with the time it arrived.
final class DelugeScreenMirror {
    var changed: (() -> Void)?
    /// Whether anyone is looking; nothing is sent to the Deluge while false.
    var wanted: () -> Bool = { false }
    private(set) var frame: [UInt8]?
    private(set) var receivedAt: Date?
    private let send: ([UInt8]) -> Bool
    private var timer: Timer?

    /// - Parameter send: delivers one sysex message to the Deluge; false when it is not connected.
    init(send: @escaping ([UInt8]) -> Bool) {
        self.send = send
        timer = Timer.scheduledTimer(withTimeInterval: DelugeScreen.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
    }
    deinit { timer?.invalidate() }

    var isLive: Bool { receivedAt.map { Date().timeIntervalSince($0) < DelugeScreen.staleAfter } ?? false }

    /// Takes any sysex from the Deluge; only full-frame replies are used.
    func receive(_ message: [UInt8]) {
        guard let next = parseDelugeScreenFrame(message) else { return }
        frame = next; receivedAt = Date()
        changed?()
    }
    private func poll() {
        guard wanted() else { return }
        _ = send(DelugeScreen.request)
        // Redraw on the poll too, so a frame turns stale on screen when replies stop.
        changed?()
    }
}

/// Draws a mirrored frame pixel for pixel, with a LIVE / STALE / NO REPLY tag; never draws anything the Deluge did not send.
final class DelugeScreenView: NSView {
    var frame128: [UInt8]? { didSet { needsDisplay = true } }
    var live = false { didSet { if live != oldValue { needsDisplay = true } } }
    /// Shown when there is no frame at all.
    var placeholder = "NO REPLY" { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    /// The screen area inside the bezel, an integer multiple of 128 × 48 so pixels stay square.
    var pixelRect: NSRect {
        let inner = bounds.insetBy(dx: 6, dy: 6)
        let scale = max(1, floor(min(inner.width / CGFloat(DelugeScreen.width), inner.height / CGFloat(DelugeScreen.height))))
        let size = NSSize(width: CGFloat(DelugeScreen.width) * scale, height: CGFloat(DelugeScreen.height) * scale)
        return NSRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2, width: size.width, height: size.height).integral
    }

    override func draw(_ dirtyRect: NSRect) {
        let bezel = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        NSColor(white: 0.02, alpha: 1).setFill(); bezel.fill()
        NSColor(white: 1, alpha: 0.12).setStroke(); bezel.lineWidth = 1; bezel.stroke()
        let screen = pixelRect
        guard let frame128, let image = delugeScreenImage(frame128) else {
            let note = NSAttributedString(string: placeholder, attributes: [.font: panelFont(10), .foregroundColor: delugeCream.withAlphaComponent(0.45)])
            note.draw(at: NSPoint(x: bounds.midX - note.size().width / 2, y: bounds.midY - note.size().height / 2))
            return
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.interpolationQuality = .none
        context.setAlpha(live ? 1 : 0.35)
        // Flipped view: draw the image upside down so row 0 lands on top.
        context.translateBy(x: 0, y: screen.maxY + screen.minY); context.scaleBy(x: 1, y: -1)
        context.draw(image, in: screen)
        context.restoreGState()
        if !live {
            let tag = NSAttributedString(string: "STALE", attributes: [.font: panelFont(9), .foregroundColor: delugeAmber])
            tag.draw(at: NSPoint(x: bounds.maxX - tag.size().width - 6, y: 4))
        }
    }
}

/// A 128 × 48 image of a frame: lit pixels white-cream, unlit black.
func delugeScreenImage(_ frame: [UInt8]) -> CGImage? {
    guard frame.count == DelugeScreen.frameBytes else { return nil }
    var pixels = [UInt8](repeating: 0, count: DelugeScreen.width * DelugeScreen.height)
    for y in 0..<DelugeScreen.height {
        for x in 0..<DelugeScreen.width where frame[(y >> 3) * DelugeScreen.width + x] & (1 << (y & 7)) != 0 {
            pixels[y * DelugeScreen.width + x] = 0xF2
        }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(width: DelugeScreen.width, height: DelugeScreen.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: DelugeScreen.width,
                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

/// The firmware's packer (util/pack.c `pack_8to7_rle`), for the self-test and the render harness.
func packDelugeRLE(_ source: [UInt8]) -> [UInt8] {
    var output: [UInt8] = []
    var index = 0
    while index < source.count {
        var run = 1
        while index + run < source.count, source[index + run] == source[index], run < 31 + 127 { run += 1 }
        let value = source[index]
        if run >= 2 {
            let first = UInt8(64 + (value & 0x80 != 0 ? 1 : 0))
            if run < 31 { output.append(first + UInt8(run << 1)) } else { output += [first + 62, UInt8(run - 31)] }
            output.append(value & 0x7F)
            index += run
        } else {
            let size = min(5, max(2, source.count - index))
            guard index + size <= source.count else {
                // A single trailing byte: a dense group of one is written as a run of one, like the firmware.
                output += [UInt8(64 + 2 + (value & 0x80 != 0 ? 1 : 0)), value & 0x7F]; index += 1; continue
            }
            let offset = [2: 0, 3: 4, 4: 12, 5: 28][size]!
            var high = 0
            for bit in 0..<size where source[index + bit] & 0x80 != 0 { high |= 1 << bit }
            output.append(UInt8(offset + high))
            output += source[index..<(index + size)].map { $0 & 0x7F }
            index += size
        }
    }
    return output
}

/// A full-frame reply as the firmware sends it.
func delugeScreenReply(_ frame: [UInt8]) -> [UInt8] {
    [0xF0, 0x00, 0x21, 0x7B, 0x01, 0x02, 0x40, 0x01, 0x00] + packDelugeRLE(frame) + [0xF7]
}

/// RLE round trip, framing and pixel order; returns one PASS line.
func delugeScreenSelfTest() -> String {
    var frame = [UInt8](repeating: 0, count: DelugeScreen.frameBytes)
    frame[0] = 0x01                    // x 0, y 0
    frame[5 * 128 + 127] = 0x80        // x 127, y 47
    for x in 10..<20 { frame[128 + x] = 0xFF }
    frame[300] = 0x93; frame[301] = 0x05; frame[302] = 0xC4
    precondition(unpackDelugeRLE(packDelugeRLE(frame)) == frame, "RLE round trip")
    precondition(parseDelugeScreenFrame(delugeScreenReply(frame)) == frame, "full-frame reply parses")
    precondition(parseDelugeScreenFrame(delugeJSONRequest("{\"ping\":{}}", seq: 1)) == nil, "other sysex ignored")
    precondition(unpackDelugeRLE([4 + 1, 0x7F, 0x01, 0x02]) == [0xFF, 0x01, 0x02], "dense group restores the high bit")
    precondition(unpackDelugeRLE([64 + 62, 9, 0x11]) == Array(repeating: 0x11, count: 40), "long run")
    guard let image = delugeScreenImage(frame), let data = image.dataProvider?.data as Data? else { preconditionFailure("image") }
    precondition(data[0] == 0xF2 && data[47 * 128 + 127] == 0xF2 && data[1] == 0, "page bit 0 = top pixel, last byte bit 7 = bottom right")
    var sent: [[UInt8]] = []
    let mirror = DelugeScreenMirror { sent.append($0); return true }
    mirror.receive(delugeScreenReply(frame))
    precondition(mirror.frame == frame && mirror.isLive, "a reply becomes the live frame")
    return "PASS: Deluge screen mirror: RLE unpack (firmware pack round trip), 0x02 full-frame framing, page/bit pixel order"
}
