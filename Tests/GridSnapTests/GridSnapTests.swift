import CoreGraphics
import Testing
@testable import GridSnap

// A 3072x1728 screen with a 30pt menu bar: the usable area is 1698pt tall.
private let area = CGRect(x: 0, y: 0, width: 3072, height: 1698)
private let spec = GridSpec()

@Test func widgetSizesMatchMeasuredWidgets() {
    #expect(spec.size(.small) == CGSize(width: 164, height: 164))
    #expect(spec.size(.medium) == CGSize(width: 344, height: 164))
    #expect(spec.size(.large) == CGSize(width: 344, height: 344))
    #expect(spec.size(.extraLarge) == CGSize(width: 704, height: 344))
}

@Test func snapsToTopLeftCell() {
    // The first real widget window is at x 8, 8pt under the menu bar; its visible part starts 16pt in.
    let size = spec.size(.small)
    let frame = CGRect(origin: CGPoint(x: 20, y: area.maxY - 16 - size.height - 5), size: size)
    let origin = GridSnap.snap(frame: frame, area: area, spec: spec, threshold: 12)
    #expect(origin == CGPoint(x: 16, y: area.maxY - 16 - size.height))
}

@Test func snapsToSecondColumn() {
    let size = spec.size(.medium)
    let frame = CGRect(origin: CGPoint(x: 190, y: 800), size: size)
    let origin = GridSnap.snap(frame: frame, area: area, spec: spec, threshold: 12)
    #expect(origin.x == 196)
}

@Test func snapsToBottomRightCell() {
    // The measured bottom-right widget window is 8pt from the right and bottom edges.
    let size = spec.size(.small)
    let frame = CGRect(origin: CGPoint(x: 3072 - 16 - 164 + 7, y: 16 - 9), size: size)
    let origin = GridSnap.snap(frame: frame, area: area, spec: spec, threshold: 12)
    #expect(origin == CGPoint(x: 3072 - 16 - 164, y: 16))
}

@Test func leavesFrameAloneOutsideThreshold() {
    let size = spec.size(.small)
    let frame = CGRect(origin: CGPoint(x: 100, y: 700), size: size)
    let origin = GridSnap.snap(frame: frame, area: area, spec: spec, threshold: 12)
    #expect(origin == frame.origin)
}

@Test func neverSnapsOutsideTheArea() {
    let size = spec.size(.small)
    let frame = CGRect(origin: CGPoint(x: -170, y: 900), size: size)
    let origin = GridSnap.snap(frame: frame, area: area, spec: spec, threshold: 400)
    #expect(origin.x == 16)
}

@Test func cellsStartAtTheAnchorCorner() {
    let topLeft = GridSnap.cells(in: area, spec: spec, anchoredAt: .topLeft)
    #expect(topLeft.first == CGRect(x: 16, y: area.maxY - 16 - 164, width: 164, height: 164))
    let bottomRight = GridSnap.cells(in: area, spec: spec, anchoredAt: .bottomRight)
    #expect(bottomRight.first == CGRect(x: 3072 - 16 - 164, y: 16, width: 164, height: 164))
    #expect(topLeft.count == 16 * 9)
}

@Test func stickyPositionSurvivesAreaAndSizeChanges() {
    let frame = CGRect(x: 3072 - 16 - 344, y: 16, width: 344, height: 164)
    let position = StickyPosition(frame: frame, area: area)
    #expect(position == StickyPosition(corner: .bottomRight, dx: 16, dy: 16))

    // Same corner on a smaller screen.
    let smaller = CGRect(x: 0, y: 0, width: 1512, height: 950)
    #expect(position.origin(size: frame.size, in: smaller) == CGPoint(x: 1512 - 16 - 344, y: 16))

    // A bigger window still hugs the same corner.
    let large = spec.size(.large)
    #expect(position.origin(size: large, in: area) == CGPoint(x: 3072 - 16 - 344, y: 16))
}

@Test func stickyPositionIsClampedIntoTheArea() {
    let position = StickyPosition(corner: .topLeft, dx: 5000, dy: 5000)
    let size = spec.size(.small)
    let origin = position.origin(size: size, in: area)
    #expect(area.contains(CGRect(origin: origin, size: size)))
}

@Test func heldWindowsGrowToTheNextUsefulSize() {
    #expect(WidgetSize.small.magnified == (4, 2))
    #expect(WidgetSize.medium.magnified == (4, 2))
    #expect(WidgetSize.large.magnified == (6, 3))
    #expect(WidgetSize.extraLarge.magnified == (6, 3))
    // 6×3 cells at the measured pitch.
    #expect(GridSpec().size(columns: 6, rows: 3) == CGSize(width: 1064, height: 524))
}
