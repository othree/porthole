import AppKit
import GridSnap

/// The grid the windows' sizes and places follow: measured from the widgets on the desktop,
/// the last one measured while there are none, or the built-in one until then or when chosen.
final class WidgetGrid {
    static let shared = WidgetGrid()

    private(set) var spec: GridSpec
    /// Called with the old and the new grid after it changed.
    var onChange: ((GridSpec, GridSpec) -> Void)?
    /// The frames of the widgets' windows, in AppKit's coordinates.
    var widgetFrames: () -> [CGRect] = WidgetGrid.framesOnDesktop
    /// A new measurement waiting to be seen a second time.
    private var candidate: GridSpec?
    private var recheck: DispatchWorkItem?

    private init() {
        spec = Self.wanted
    }

    private static var wanted: GridSpec {
        Preferences.defaultGridOnly ? GridSpec() : Preferences.measuredGrid ?? GridSpec()
    }

    /// Measures the widgets, if there are any. A changed grid counts once it is seen twice in
    /// a row, so widgets caught in the middle of an animation change nothing.
    func measure() {
        guard !Preferences.defaultGridOnly,
              let found = GridSpec.measured(from: widgetFrames(), in: NSScreen.screens.map(\.widgetArea)),
              found != spec || Preferences.measuredGrid == nil
        else {
            candidate = nil
            return
        }
        guard candidate == found else {
            candidate = found
            return measureAgainSoon()
        }
        // Not under the pointer: a window being dragged would jump.
        guard NSEvent.pressedMouseButtons == 0 else { return measureAgainSoon() }
        candidate = nil
        Preferences.measuredGrid = found
        log(L("依桌面小工具量到的格線：一格 %@，邊距 %@", Double(found.pitch), Double(found.margin)))
        apply()
    }

    private func measureAgainSoon() {
        recheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.measure() }
        recheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// Takes up the grid the preferences now ask for.
    func apply() {
        let old = spec
        spec = Self.wanted
        if spec != old { onChange?(old, spec) }
    }

    /// Where the desktop's widgets are. Needs no permission: only names and pictures of windows do.
    private static func framesOnDesktop() -> [CGRect] {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]]
        else { return [] }
        // Notification Center draws them, two levels above the desktop's icons.
        let owners = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
            .map(\.processIdentifier))
        let level = Int(CGWindowLevelForKey(.desktopIconWindow)) + 2
        return windows.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID] as? pid_t, owners.contains(owner),
                  window[kCGWindowLayer] as? Int == level,
                  // One that is not drawn is no widget anybody sees.
                  window[kCGWindowAlpha] as? Double ?? 1 > 0,
                  let bounds = window[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        }
    }
}
