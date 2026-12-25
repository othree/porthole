import AppKit

/// A command from a `porthole://` address, for other apps and scripts: Shortcuts,
/// Home Assistant (through `open`), a launcher.
///
///     porthole://show/大門        porthole://hide/all
///     porthole://toggle/大門      porthole://pause/all   porthole://resume/大門
///     porthole://zoom/大門?size=6x3&seconds=15          porthole://unzoom/all
///     porthole://reconnect/大門   porthole://cameras/hide (or show, toggle)
///
/// The window is named by its name, as in the menu, or by its id; no name, or `all`, means every window.
struct RemoteCommand: Equatable {
    enum Action: String {
        case show, hide, toggle, pause, resume, zoom, unzoom, reconnect, mute, unmute, cameras
    }

    enum Target: Equatable {
        case all
        case window(String)
    }

    var action: Action
    var target: Target = .all
    /// For `zoom`: the size to show the window at.
    var size: HoldZoom?
    /// For `zoom`: how long, before it goes back.
    var seconds: TimeInterval = 10
    /// For `cameras`: show, hide or toggle.
    var cameraAction: Action?

    init(action: Action, target: Target = .all) {
        self.action = action
        self.target = target
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "porthole",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              let action = Action(rawValue: host)
        else { return nil }
        self.action = action
        // Split before decoding, and decode once, so a name may hold "%" and an encoded "/".
        let rest = components.percentEncodedPath.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        let items = components.queryItems ?? []
        func query(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if action == .cameras {
            guard let what = rest.first.flatMap({ Action(rawValue: $0.lowercased()) }),
                  [.show, .hide, .toggle].contains(what) else { return nil }
            cameraAction = what
            return
        }
        if let name = rest.first, !name.isEmpty, name.lowercased() != "all" {
            target = .window(rest.joined(separator: "/"))
        }
        if action == .zoom {
            if let text = query("size") {
                guard let size = HoldZoom.allCases.first(where: { $0 != .off && $0.title == text.replacingOccurrences(of: "x", with: "×") })
                else { return nil }
                self.size = size
            }
            if let text = query("seconds") {
                guard let seconds = Double(text), seconds > 0 else { return nil }
                self.seconds = min(seconds, 3600)
            }
        }
    }
}
