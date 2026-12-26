import CoreGraphics

// Working out the grid from the widgets on the desktop, and moving windows from one grid to another.

extension GridSpec {
    /// Widths and heights, in cells, that a widget comes in.
    private static let shapes: [(columns: CGFloat, rows: CGFloat)] = [(1, 1), (2, 1), (2, 2), (4, 2)]
    /// Cells believed to be real. The upper bound is twice the lower one, so a size never fits
    /// two pitches: 360 × 360 is a large widget at 180, not a small one at 360.
    private static let pitches: Range<CGFloat> = 120..<240
    /// A gap to the screen's edge larger than this is a widget placed elsewhere, not the margin.
    private static let largestMargin: CGFloat = 24

    /// The grid that the frames of the widgets' windows follow, or nil when they do not tell.
    /// What cannot be read from them, such as the padding inside a window, is as in `base`.
    public static func measured(from widgets: [CGRect], in areas: [CGRect], base: GridSpec = GridSpec()) -> GridSpec? {
        let found = widgets.compactMap { pitch(of: $0.size) }
        // One being opened or resized just now must not decide for the others.
        guard let pitch = mostCommon(found), found.filter({ $0 == pitch }).count * 2 > widgets.count else { return nil }
        var spec = base
        spec.pitch = pitch

        var gaps: [CGFloat] = []
        for widget in widgets {
            guard let area = areas.first(where: { $0.contains(CGPoint(x: widget.midX, y: widget.midY)) }) else { continue }
            let sides = [
                min(widget.minX - area.minX, area.maxX - widget.maxX),
                min(widget.minY - area.minY, area.maxY - widget.maxY),
            ]
            gaps += sides.filter { $0 >= 0 }
                .map { rounded($0.truncatingRemainder(dividingBy: pitch)) }
                .filter { $0 <= largestMargin }
        }
        // One gap alone may be chance.
        if let margin = mostCommon(gaps), gaps.filter({ $0 == margin }).count > 1 { spec.margin = margin }
        return spec
    }

    private static func pitch(of size: CGSize) -> CGFloat? {
        for shape in shapes {
            let across = size.width / shape.columns, down = size.height / shape.rows
            if abs(across - down) <= 0.5, pitches.contains(across) { return rounded(across) }
        }
        return nil
    }

    /// To half points, the finest a Retina screen shows.
    private static func rounded(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }

    private static func mostCommon(_ values: [CGFloat]) -> CGFloat? {
        Dictionary(grouping: values) { $0 }
            .max { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) }?.key
    }
}

extension StickyPosition {
    /// The same cell on another grid. A distance that is not on the old grid stays as it is.
    public func moved(from old: GridSpec, to new: GridSpec) -> StickyPosition {
        func move(_ distance: CGFloat) -> CGFloat {
            guard old.pitch > 0 else { return distance }
            let cell = (distance - old.margin - old.inset) / old.pitch
            guard cell > -0.5, abs(cell - cell.rounded()) * old.pitch <= 1 else { return distance }
            return new.margin + new.inset + cell.rounded() * new.pitch
        }
        return StickyPosition(corner: corner, dx: move(dx), dy: move(dy))
    }
}
