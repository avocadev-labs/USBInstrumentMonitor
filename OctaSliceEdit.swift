import Foundation

/// Avocado-style slice editing for the SAMPLER waveform. Pure functions on `[Slice]`: every result is renumbered 1…n,
/// ordered, non-overlapping and capped at the Octatrack's 64 slices per .ot.
enum OctaSliceEdit {
    static let maxSlices = OctaSamplerConfig.maxSlices
    /// Shortest slice a cut or a marker drag may leave (about 1 ms at 44.1 kHz).
    static let minLength = 44

    /// `count` equal slices from `frame` to the end of the file; what lies before `frame` is not sliced (as in Avocado.wav).
    /// - Parameters:
    ///   - frame: where the first slice starts.
    ///   - count: wanted slices (capped at 64 and at the frames left).
    ///   - total: file length in frames.
    /// - Returns: the new slices, empty when nothing is left after `frame`.
    static func equal(from frame: Int, count: Int, total: Int) -> [Slice] {
        let start = min(max(frame, 0), total), span = total - start
        let cells = min(count, maxSlices, span)
        guard cells > 0 else { return [] }
        let edges = (0...cells).map { start + Int((Double($0) * Double(span) / Double(cells)).rounded()) }
        return (0..<cells).map { Slice(id: $0 + 1, start: edges[$0], end: edges[$0 + 1]) }
    }

    /// Cuts the slice under `frame` in two there.
    /// - Returns: the new slices, or nil when nothing changes: outside every slice, too close to an edge, or 64 already.
    static func split(_ slices: [Slice], at frame: Int) -> [Slice]? {
        guard slices.count < maxSlices,
              let index = slices.firstIndex(where: { frame - $0.start >= minLength && $0.end - frame >= minLength }) else { return nil }
        var out = slices
        out[index].end = frame
        out.insert(Slice(id: 0, start: frame, end: slices[index].end), at: index + 1)
        return renumbered(out)
    }

    /// Removes the cut at the start of slice `index` by merging it into the slice before (touching slices only).
    /// - Returns: the new slices, or nil when slice `index` has no touching neighbour on its left.
    static func merge(_ slices: [Slice], into index: Int) -> [Slice]? {
        guard index > 0, slices.indices.contains(index), slices[index - 1].end == slices[index].start else { return nil }
        var out = slices
        out[index - 1].end = slices[index].end
        out.remove(at: index)
        return renumbered(out)
    }

    /// Moves the start of slice `index` to `frame`, dragging the touching end of the slice before along with it.
    /// Clamped so no slice gets shorter than `minLength`.
    static func moveStart(_ slices: [Slice], of index: Int, to frame: Int) -> [Slice] {
        guard slices.indices.contains(index) else { return slices }
        let touching = index > 0 && slices[index - 1].end == slices[index].start
        let lower = touching ? slices[index - 1].start + minLength : (index > 0 ? slices[index - 1].end : 0)
        let upper = slices[index].end - minLength
        guard lower <= upper else { return slices }
        var out = slices
        out[index].start = min(max(frame, lower), upper)
        if touching { out[index - 1].end = out[index].start }
        return out
    }

    /// The slice whose start lies within `tolerance` frames of `frame`, nearest first; slice 0 counts only when it does
    /// not start the file, so the file edge is never grabbed as a marker.
    static func marker(near frame: Int, in slices: [Slice], tolerance: Int) -> Int? {
        slices.indices.filter { abs(slices[$0].start - frame) <= tolerance && ($0 > 0 || slices[$0].start > 0) }
            .min { abs(slices[$0].start - frame) < abs(slices[$1].start - frame) }
    }

    private static func renumbered(_ slices: [Slice]) -> [Slice] {
        slices.enumerated().map { Slice(id: $0.offset + 1, start: $0.element.start, end: $0.element.end, label: $0.element.label) }
    }
}

/// Pure checks for the slice editing.
func octaSliceEditSelfTest() -> String {
    let four = OctaSliceEdit.equal(from: 100, count: 4, total: 500)
    precondition(four.map(\.start) == [100, 200, 300, 400] && four.last?.end == 500 && four.map(\.id) == [1, 2, 3, 4], "equal from the mouse")
    precondition(OctaSliceEdit.equal(from: 0, count: 99, total: 10_000).count == 64, "capped at 64")
    precondition(OctaSliceEdit.equal(from: 500, count: 3, total: 500).isEmpty && OctaSliceEdit.equal(from: 498, count: 9, total: 500).count == 2)
    let cut = OctaSliceEdit.split(four, at: 250)!
    precondition(cut.map(\.start) == [100, 200, 250, 300, 400] && cut[1].end == 250 && cut.map(\.id) == [1, 2, 3, 4, 5], "split")
    precondition(OctaSliceEdit.split(four, at: 210) == nil && OctaSliceEdit.split(four, at: 50) == nil, "too close / outside")
    precondition(OctaSliceEdit.split(OctaSliceEdit.equal(from: 0, count: 64, total: 64_000), at: 500) == nil, "no 65th slice")
    let merged = OctaSliceEdit.merge(cut, into: 2)!
    precondition(merged == OctaSliceEdit.equal(from: 100, count: 4, total: 500), "merge undoes split")
    precondition(OctaSliceEdit.merge(four, into: 0) == nil)
    let moved = OctaSliceEdit.moveStart(four, of: 2, to: 260)
    precondition(moved[1].end == 260 && moved[2].start == 260, "drag moves the shared marker")
    precondition(OctaSliceEdit.moveStart(four, of: 2, to: 0)[2].start == 200 + OctaSliceEdit.minLength, "drag clamped")
    precondition(OctaSliceEdit.marker(near: 203, in: four, tolerance: 5) == 1 && OctaSliceEdit.marker(near: 150, in: four, tolerance: 5) == nil)
    precondition(OctaSliceEdit.marker(near: 2, in: OctaSliceEdit.equal(from: 0, count: 2, total: 100), tolerance: 5) == nil, "file edge not a marker")
    return "PASS: Octatrack slicer: N equal from the mouse, cut / merge / drag markers, 64-slice cap"
}
