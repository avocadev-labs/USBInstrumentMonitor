import Cocoa

// compare_renders <before-folder> <after-folder> [tolerance]
// Compares every PNG of the same name in two `--render-rytm` folders and prints, per image, the share of pixels whose
// largest channel difference exceeds `tolerance` (default 24 of 255) and the largest difference seen. The panel grain is
// random per process, so identical drawings still differ by a few levels everywhere; a real change shows as a cluster of
// pixels over the tolerance. Exit status 1 when any image has more than 0.1 % of its pixels over the tolerance.

func pixels(_ url: URL) -> (data: [UInt8], width: Int, height: Int)? {
    guard let image = NSImage(contentsOf: url), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let width = cg.width, height = cg.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
    return (data, width, height)
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else { print("usage: compare_renders <before> <after> [tolerance]"); exit(2) }
let before = URL(fileURLWithPath: arguments[1]), after = URL(fileURLWithPath: arguments[2])
let tolerance = arguments.count > 3 ? Int(arguments[3]) ?? 24 : 24
let names = (try? FileManager.default.contentsOfDirectory(atPath: before.path))?.filter { $0.hasSuffix(".png") }.sorted() ?? []
var failed = false
for name in names {
    guard let a = pixels(before.appendingPathComponent(name)) else { print("\(name): unreadable before"); failed = true; continue }
    guard let b = pixels(after.appendingPathComponent(name)) else { print("\(name): MISSING after"); failed = true; continue }
    guard a.width == b.width, a.height == b.height else { print("\(name): SIZE \(a.width)×\(a.height) → \(b.width)×\(b.height)"); failed = true; continue }
    var over = 0, largest = 0
    for index in stride(from: 0, to: a.data.count, by: 4) {
        var difference = 0
        for channel in 0..<4 { difference = max(difference, abs(Int(a.data[index + channel]) - Int(b.data[index + channel]))) }
        largest = max(largest, difference)
        if difference > tolerance { over += 1 }
    }
    let share = Double(over) / Double(a.width * a.height) * 100
    let verdict = share > 0.1 ? "CHANGED" : "same"
    if share > 0.1 { failed = true }
    print(String(format: "%@: %.3f%% over %d (max %d) %@", name, share, tolerance, largest, verdict))
}
exit(failed ? 1 : 0)
