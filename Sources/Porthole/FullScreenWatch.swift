import AppKit

/// Notices another app's window covering a whole screen, such as a video played full screen in a browser
/// or an app in full-screen mode, so windows kept on top can step behind it.
final class FullScreenWatch {
    /// Called on the main thread after every check with the frames of the screens that are covered.
    var onChange: (([NSRect]) -> Void)?
    /// Whether to look at all: false while no window is kept on top, to save the work.
    var isNeeded: () -> Bool = { false }

    private(set) var covered: [NSRect] = []
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard timer == nil else { return }
        // A page going full screen changes neither the app in front nor the desktop, so it is also checked periodically.
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 0.5
        self.timer = timer
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // The new desktop's windows are listed a moment after the notice.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.check() }
            })
        }
        check()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        update([])
    }

    func check() {
        update(isNeeded() ? Self.coveredScreens() : [])
    }

    private func update(_ screens: [NSRect]) {
        let changed = screens != covered
        covered = screens
        // Skip work when nothing is covered and nothing changed; when covered, notify so new floating windows step aside too.
        guard changed || !screens.isEmpty else { return }
        onChange?(screens)
    }

    /// Screens that an ordinary window of another app covers entirely, menu bar included.
    /// A window that is only zoomed leaves the menu bar showing, so it does not count.
    static func coveredScreens() -> [NSRect] {
        guard let primary = NSScreen.screens.first?.frame else { return [] }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        let windows: [CGRect] = list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowOwnerPID as String] as? Int32 != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        return NSScreen.screens.map(\.frame).filter { frame in
            // Window bounds count from the top of the main screen.
            let flipped = CGRect(x: frame.minX, y: primary.maxY - frame.maxY, width: frame.width, height: frame.height)
            return windows.contains { $0.insetBy(dx: -1, dy: -1).contains(flipped) }
        }
    }
}
