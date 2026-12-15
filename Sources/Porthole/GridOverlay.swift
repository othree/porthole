import AppKit
import GridSnap

/// Draws the widget grid over a screen while the player window is being dragged.
final class GridOverlayController {
    private let window: NSWindow
    private let view = GridOverlayView()
    private var shown: (screen: NSScreen, corner: Corner)?

    init() {
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = view
    }

    /// Shows the grid anchored at `corner` of `area`, just under a window at `level`.
    func show(on screen: NSScreen, area: CGRect, spec: GridSpec, corner: Corner, below level: NSWindow.Level) {
        if let shown, shown.screen == screen, shown.corner == corner, window.isVisible { return }
        shown = (screen, corner)
        window.level = NSWindow.Level(rawValue: level.rawValue - 1)
        window.setFrame(screen.frame, display: false)
        view.cells = GridSnap.cells(in: area, spec: spec, anchoredAt: corner).map {
            $0.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        }
        view.needsDisplay = true
        window.orderFront(nil)
    }

    func hide() {
        shown = nil
        window.orderOut(nil)
    }
}

private final class GridOverlayView: NSView {
    var cells: [CGRect] = []

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.07).setFill()
        NSColor.white.withAlphaComponent(0.45).setStroke()
        for cell in cells where cell.intersects(dirtyRect) {
            let path = NSBezierPath(roundedRect: cell.insetBy(dx: 0.5, dy: 0.5), xRadius: 22, yRadius: 22)
            path.lineWidth = 1
            path.fill()
            path.stroke()
        }
    }
}
