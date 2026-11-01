import Cocoa

/// The Synthstrom pixel mark, quantised cell by cell from the firmware repository's `assets/DelugeLogo.png`
/// (58 × 55 px, 4 px squares on a 3.9 px pitch): 11 columns × 10 rows, 25 squares in diagonal runs.
enum DelugeLogo {
    static let columns = 11
    /// Lit columns of each row, top row first.
    static let rows: [[Int]] = [[1, 4], [2, 5], [0, 3, 6], [1, 4, 7], [2], [3, 5, 8], [1, 6, 9], [2, 5, 7, 10], [3, 6], [4, 7]]
    static var cells: [(column: Int, row: Int)] { rows.enumerated().flatMap { row in row.element.map { ($0, row.offset) } } }

    /// The mark as an SVG of one `<rect>` per square, sized in whole pixels so it never resamples.
    /// - Parameters:
    ///   - cell: side of one square in SVG units.
    ///   - color: fill colour as a CSS hex string.
    /// - Returns: a standalone SVG document.
    static func svg(cell: Int = 4, color: String = "#F3EBDD") -> String {
        let rects = cells.map { "<rect x=\"\($0.column * cell)\" y=\"\($0.row * cell)\" width=\"\(cell)\" height=\"\(cell)\"/>" }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(columns * cell)\" height=\"\(rows.count * cell)\" "
            + "viewBox=\"0 0 \(columns * cell) \(rows.count * cell)\" fill=\"\(color)\" shape-rendering=\"crispEdges\">"
            + rects.joined() + "</svg>"
    }

    /// Fills every square of the mark with the current fill colour.
    /// - Parameters:
    ///   - origin: bottom-left corner of the mark.
    ///   - cell: side of one square in points; use a multiple of 0.5 so squares land on Retina pixels.
    static func fill(at origin: NSPoint, cell: CGFloat) {
        let height = CGFloat(rows.count) * cell
        for square in cells {
            NSRect(x: origin.x + CGFloat(square.column) * cell, y: origin.y + height - CGFloat(square.row + 1) * cell, width: cell, height: cell).fill()
        }
    }
}
