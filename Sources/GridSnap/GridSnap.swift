import CoreGraphics

/// The macOS desktop widget grid, measured on macOS 27 from the real widget windows:
/// widget windows tile at a 180pt pitch, start 8pt from the edge of the usable area,
/// and the visible widget is inset 8pt inside its window (so a small widget is 164pt).
public struct GridSpec: Codable, Equatable, Sendable {
    /// Distance between the same edge of two neighbouring cells.
    public var pitch: CGFloat
    /// Gap between the usable area's edge and the first cell.
    public var margin: CGFloat
    /// Padding between a cell and the visible widget inside it.
    public var inset: CGFloat

    public init(pitch: CGFloat = 180, margin: CGFloat = 8, inset: CGFloat = 8) {
        self.pitch = pitch
        self.margin = margin
        self.inset = inset
    }

    /// Visible size of a widget spanning the given number of cells.
    public func size(columns: Int, rows: Int) -> CGSize {
        CGSize(
            width: CGFloat(columns) * pitch - 2 * inset,
            height: CGFloat(rows) * pitch - 2 * inset
        )
    }

    public func size(_ widget: WidgetSize) -> CGSize {
        size(columns: widget.columns, rows: widget.rows)
    }
}

public enum WidgetSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large, extraLarge

    public var columns: Int {
        switch self {
        case .small: 1
        case .medium, .large: 2
        case .extraLarge: 4
        }
    }

    public var rows: Int {
        switch self {
        case .small, .medium: 1
        case .large, .extraLarge: 2
        }
    }

    /// The cells a window of this size covers while it is held down for a closer look:
    /// the two small sizes grow to 4×2, the two large ones to 6×3.
    public var magnified: (columns: Int, rows: Int) {
        switch self {
        case .small, .medium: (4, 2)
        case .large, .extraLarge: (6, 3)
        }
    }
}

public enum Corner: String, Codable, CaseIterable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight

    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isTop: Bool { self == .topLeft || self == .topRight }

    /// The corner of `area` closest to `point`. Coordinates are AppKit style (y grows upward).
    public static func nearest(to point: CGPoint, in area: CGRect) -> Corner {
        let left = point.x < area.midX
        let top = point.y >= area.midY
        switch (left, top) {
        case (true, true): return .topLeft
        case (false, true): return .topRight
        case (true, false): return .bottomLeft
        case (false, false): return .bottomRight
        }
    }
}

/// All rectangles use AppKit screen coordinates: origin at the bottom left, y grows upward.
public enum GridSnap {
    /// Returns the origin `frame` should move to. Each axis snaps on its own, to the
    /// nearest grid line within `threshold`; an axis with no line in range is left alone.
    ///
    /// The widget grid is anchored at every corner of `area`, so each axis has two sets
    /// of lines: one counted from the low edge and one counted from the high edge.
    /// The frame snaps to the grid of the corner it is closest to.
    public static func snap(
        frame: CGRect,
        area: CGRect,
        spec: GridSpec,
        threshold: CGFloat
    ) -> CGPoint {
        CGPoint(
            x: snapAxis(low: frame.minX, length: frame.width,
                        areaLow: area.minX, areaHigh: area.maxX,
                        spec: spec, threshold: threshold),
            y: snapAxis(low: frame.minY, length: frame.height,
                        areaLow: area.minY, areaHigh: area.maxY,
                        spec: spec, threshold: threshold)
        )
    }

    static func snapAxis(
        low: CGFloat, length: CGFloat,
        areaLow: CGFloat, areaHigh: CGFloat,
        spec: GridSpec, threshold: CGFloat
    ) -> CGFloat {
        guard spec.pitch > 0 else { return low }
        let edge = spec.margin + spec.inset
        let maxIndex = max(0, ((areaHigh - areaLow - 2 * spec.margin) / spec.pitch).rounded(.down) - 1)

        // The two sets of lines do not coincide unless the area is a multiple of the pitch,
        // so a frame uses the grid of the half of the area its centre is in.
        let best: CGFloat
        if low + length / 2 < (areaLow + areaHigh) / 2 {
            // Lines counted from the low edge: the frame's low edge sits on them.
            let first = areaLow + edge
            let index = min(max(((low - first) / spec.pitch).rounded(), 0), maxIndex)
            best = first + index * spec.pitch
        } else {
            // Lines counted from the high edge: the frame's high edge sits on them.
            let first = areaHigh - edge
            let index = min(max(((first - low - length) / spec.pitch).rounded(), 0), maxIndex)
            best = first - index * spec.pitch - length
        }
        return abs(best - low) <= threshold ? best : low
    }

    /// Visible rectangles of every small cell of the grid anchored at `corner`.
    public static func cells(in area: CGRect, spec: GridSpec, anchoredAt corner: Corner) -> [CGRect] {
        guard spec.pitch > 0 else { return [] }
        let columns = Int(((area.width - 2 * spec.margin) / spec.pitch).rounded(.down))
        let rows = Int(((area.height - 2 * spec.margin) / spec.pitch).rounded(.down))
        guard columns > 0, rows > 0 else { return [] }
        let side = spec.pitch - 2 * spec.inset
        let edge = spec.margin + spec.inset
        var result: [CGRect] = []
        result.reserveCapacity(columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = corner.isLeft
                    ? area.minX + edge + CGFloat(column) * spec.pitch
                    : area.maxX - edge - CGFloat(column) * spec.pitch - side
                let y = corner.isTop
                    ? area.maxY - edge - CGFloat(row) * spec.pitch - side
                    : area.minY + edge + CGFloat(row) * spec.pitch
                result.append(CGRect(x: x, y: y, width: side, height: side))
            }
        }
        return result
    }
}

/// A window position stored relative to the nearest corner of its screen area, so the
/// window stays by that corner when the resolution, the Dock or the window size changes.
public struct StickyPosition: Codable, Equatable, Sendable {
    public var corner: Corner
    /// Horizontal distance from the area's corner to the window's same corner, inward.
    public var dx: CGFloat
    /// Vertical distance from the area's corner to the window's same corner, inward.
    public var dy: CGFloat

    public init(corner: Corner, dx: CGFloat, dy: CGFloat) {
        self.corner = corner
        self.dx = dx
        self.dy = dy
    }

    public init(frame: CGRect, area: CGRect) {
        let corner = Corner.nearest(to: CGPoint(x: frame.midX, y: frame.midY), in: area)
        self.corner = corner
        self.dx = corner.isLeft ? frame.minX - area.minX : area.maxX - frame.maxX
        self.dy = corner.isTop ? area.maxY - frame.maxY : frame.minY - area.minY
    }

    /// Origin for a window of `size`, kept fully inside `area` when it fits.
    public func origin(size: CGSize, in area: CGRect) -> CGPoint {
        var x = corner.isLeft ? area.minX + dx : area.maxX - dx - size.width
        var y = corner.isTop ? area.maxY - dy - size.height : area.minY + dy
        x = min(max(x, area.minX), max(area.minX, area.maxX - size.width))
        y = min(max(y, area.minY), max(area.minY, area.maxY - size.height))
        return CGPoint(x: x, y: y)
    }
}
