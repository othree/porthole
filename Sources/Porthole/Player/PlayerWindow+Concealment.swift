import AppKit

/// Why a window is put away for now.
enum Concealment: Int, Hashable {
    /// Every window, by the shortcut or a command.
    case all
    /// Camera windows, by the shortcut or a command.
    case cameras
    /// Outside the window's schedule.
    case schedule

    var text: String {
        switch self {
        case .all: L("全部暫時隱藏中")
        case .cameras: L("攝影機暫時隱藏中")
        case .schedule: L("排程時段外，已隱藏")
        }
    }
}

extension PlayerWindowController {
    /// Puts the window away for a reason, or brings it back when no reason is left.
    func setConcealed(_ reason: Concealment, _ on: Bool) {
        let before = !concealments.isEmpty
        if on {
            concealments.insert(reason)
        } else {
            concealments.remove(reason)
        }
        let after = !concealments.isEmpty
        guard before != after, !config.hidden else { return }
        if after {
            log("[\(config.name)] \(reason.text)")
            putAway()
        } else {
            log(L("[%@] 回到畫面上", config.name))
            show()
        }
    }

    /// Whether the window's addresses include a camera.
    var showsCamera: Bool {
        let text = settings.url(for: id).lowercased()
        return text.contains("rtsp://") || text.contains("rtsps://")
    }
}
