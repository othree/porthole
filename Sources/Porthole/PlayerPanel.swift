import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

extension NSScreen {
    /// A stable identifier for the display, the same across restarts and reconnects.
    var stableID: String {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
        else { return localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// The area desktop widgets are laid out in: the whole screen below the menu bar.
    /// Measured on macOS 27: widgets ignore the Dock and are placed against the screen edges.
    var widgetArea: CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: visibleFrame.maxY - frame.minY)
    }
}

final class PlayerPanel: NSPanel {
    // A borderless panel refuses key status by default; allow it so the context menu works normally.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
