import Cocoa

// Octatrack panel look (orange light): grid geometry, channel lights, the checkbox and the panel surface.
// The font, panel width/margin and Rytm white shared by every machine live in PanelStyle.swift. Keys live in HardwareKeys.swift / HardwareKeyStyle.swift.


/// Octatrack panel geometry, in points.
enum OctaMetrics {
    static let width = PanelMetrics.width
    static let margin = PanelMetrics.margin
    static let rowPitch: CGFloat = 58
    static let keyHeight: CGFloat = 44
    /// Stereo pair key and mono key widths; the pair key is wider like on the reference panel.
    static let pairKeyWidth: CGFloat = 74
    static let monoKeyWidth: CGFloat = 56
    static let keyGap: CGFloat = 6
    /// Outer column: the T1–T8 track key, or the MAIN / CUE label.
    static let trackColumnWidth: CGFloat = 52
    static let trackColumnGap: CGFloat = 10
    /// Space between the last track row and the MAIN / CUE row (the divider sits in the middle).
    static let sectionGap: CGFloat = 26
    /// MAIN / CUE row: tall enough for the two stacked mode-key columns in the centre.
    static let outputRowHeight: CGFloat = 72
    static let modeKeySize = NSSize(width: 70, height: 28)
    static let modeCaptionHeight: CGFloat = 16
    /// Width of one mirrored half: track column + pair + L + R.
    static var sideWidth: CGFloat { trackColumnWidth + trackColumnGap + pairKeyWidth + 2 * (keyGap + monoKeyWidth) }
}

/// Where the mirrored routing grid puts everything; rects are relative to the grid's bottom-left origin.
struct OctaGridLayout {
    /// One rect per choice (pair × stereo, L, R), in `choices` order.
    var keys: [NSRect] = []
    /// One rect per pair: the square T1–T8 key slot for tracks, the MAIN / CUE label slot for the outputs.
    var labels: [NSRect] = []
    /// Track 8 Normal / Master, Cue Normal / Studio mode keys, centred under the empty middle.
    var modeKeys: [NSRect] = []
    /// Captions over the two mode-key columns.
    var modeCaptions: [NSRect] = []
    /// Horizontal line between the track rows and the MAIN / CUE row.
    var divider: NSRect = .zero
}

/// Mirrored routing grid after the MKII's front panel: T1–T4 on the left as `T | pair | L | R`, T5–T8 on the right as
/// `L | R | pair | T`, then `MAIN | 17–18 | 17 | 18` left and `CUE | 19–20 | 19 | 20` right. Channel numbers never change order.
/// - Parameters:
///   - pairs: number of channel pairs (10 on octabam; extra pairs beyond Cue continue in further output rows).
///   - width: width of the grid view.
///   - height: height of the grid view, from `octaGridHeight`.
/// - Returns: the frames of every key, label slot, mode key and the divider.
func octaGridLayout(pairs: Int, width: CGFloat, height: CGFloat) -> OctaGridLayout {
    let m = OctaMetrics.self
    var layout = OctaGridLayout()
    let trackTop = height, outputTop = height - octaTrackRowsHeight(pairs: pairs) - m.sectionGap
    for pair in 0..<pairs {
        let isTrack = pair < 8
        let right = isTrack ? pair >= 4 : (pair - 8) % 2 == 1
        let row = isTrack ? pair % 4 : (pair - 8) / 2
        let rowHeight = isTrack ? m.rowPitch : m.outputRowHeight
        let y = (isTrack ? trackTop : outputTop) - CGFloat(row) * rowHeight - (rowHeight + m.keyHeight) / 2
        // Outer column, then the three keys in stereo, L, R order measured inwards from that side's outer edge.
        let slot = isTrack ? NSRect(x: 0, y: y - 4, width: m.trackColumnWidth, height: m.keyHeight + 8)
                           : NSRect(x: 0, y: y + 12, width: m.trackColumnWidth + 8, height: 20)
        let pairX = m.trackColumnWidth + m.trackColumnGap
        var xs = [pairX, pairX + m.pairKeyWidth + m.keyGap, pairX + m.pairKeyWidth + 2 * m.keyGap + m.monoKeyWidth]
        let widths = [m.pairKeyWidth, m.monoKeyWidth, m.monoKeyWidth]
        var label = slot
        if right && isTrack {
            // Mirror the column order (L R pair T) but keep each key's width.
            let ordered = [(1, m.monoKeyWidth), (2, m.monoKeyWidth), (0, m.pairKeyWidth)]
            var x = width - m.sideWidth
            for (index, keyWidth) in ordered { xs[index] = x; x += keyWidth + m.keyGap }
            label.origin.x = width - m.trackColumnWidth
        } else if right {
            // CUE keeps the MAIN order (label | pair | L | R) on the right half.
            xs = xs.map { $0 + width - m.sideWidth }
            label.origin.x = width - m.sideWidth
        }
        layout.labels.append(label)
        for key in 0..<3 { layout.keys.append(NSRect(x: xs[key], y: y, width: widths[key], height: m.keyHeight)) }
    }
    let columns = 2, columnGap = (width - 2 * m.sideWidth - CGFloat(columns) * m.modeKeySize.width) / 3
    let modeTop = outputTop - (m.outputRowHeight - m.modeCaptionHeight - 2 * m.modeKeySize.height) / 2
    for column in 0..<columns {
        let x = m.sideWidth + columnGap + CGFloat(column) * (m.modeKeySize.width + columnGap)
        layout.modeCaptions.append(NSRect(x: x - 10, y: modeTop - m.modeCaptionHeight, width: m.modeKeySize.width + 20, height: m.modeCaptionHeight))
        for key in 0..<2 {
            let y = modeTop - m.modeCaptionHeight - CGFloat(key + 1) * m.modeKeySize.height
            layout.modeKeys.append(NSRect(origin: NSPoint(x: x, y: y), size: m.modeKeySize))
        }
    }
    layout.divider = NSRect(x: 0, y: outputTop + m.sectionGap / 2, width: width, height: 1)
    return layout
}

/// Height of the four track rows (fewer when the machine streams fewer pairs).
func octaTrackRowsHeight(pairs: Int) -> CGFloat { CGFloat(min(max(pairs, 1), 4)) * OctaMetrics.rowPitch }

/// Height the mirrored routing grid needs for `pairs` channel pairs: track rows, divider gap, MAIN / CUE rows.
func octaGridHeight(pairs: Int) -> CGFloat {
    let outputRows = CGFloat(max(0, (pairs - 8 + 1) / 2))
    return octaTrackRowsHeight(pairs: pairs) + OctaMetrics.sectionGap + max(1, outputRows) * OctaMetrics.outputRowHeight
}

/// Eight MIDI track keys spread evenly across one row.
/// - Parameter width: width of the row.
/// - Returns: key rects relative to the row's origin.
func octaMIDIKeyFrames(width: CGFloat) -> [NSRect] {
    let gap: CGFloat = 8, keyWidth = (width - gap * 7) / 8
    return (0..<8).map { NSRect(x: CGFloat($0) * (keyWidth + gap), y: 0, width: keyWidth, height: OctaMetrics.keyHeight) }
}
