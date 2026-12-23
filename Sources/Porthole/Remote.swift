import AppKit
import Carbon.HIToolbox

/// When a window is shown: on some days of the week, between two times of day.
/// A range that ends at or before it starts runs past midnight into the next day
/// (22:00–07:00), and belongs to the day it starts on. The same start and end means all day.
struct ShowSchedule: Codable, Equatable {
    /// What happens outside the times.
    enum Mode: String, Codable, CaseIterable {
        /// The window is put away and stops.
        case show
        /// The window stays; what was playing pauses, and plays again when the times come round.
        case play

        var title: String {
            switch self {
            case .show: L("隱藏並停止")
            case .play: L("暫停播放")
            }
        }
    }

    var mode: Mode = .show
    /// Days as `Calendar` counts them: 1 is Sunday, 7 is Saturday.
    var days: Set<Int> = Set(1...7)
    /// Minutes since midnight.
    var start = 18 * 60
    var end = 23 * 60

    func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday else { return true }
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let yesterday = weekday == 1 ? 7 : weekday - 1
        if start == end { return days.contains(weekday) }
        if start < end { return days.contains(weekday) && minute >= start && minute < end }
        return (days.contains(weekday) && minute >= start) || (days.contains(yesterday) && minute < end)
    }

    static func time(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static let dayNames = [L("日"), L("一"), L("二"), L("三"), L("四"), L("五"), L("六")]

    var summary: String {
        let dayText: String
        switch days {
        case Set(1...7): dayText = L("每天")
        case Set(2...6): dayText = L("週一到週五")
        case [1, 7]: dayText = L("週末")
        default:
            let valid = days.filter { (1...7).contains($0) }.sorted()
            if valid.isEmpty { return L("不顯示") }
            dayText = L("週") + valid.map { Self.dayNames[$0 - 1] }.joined(separator: L("、"))
        }
        if start == end { return dayText + L("整天") }
        return "\(dayText) \(Self.time(start))–\(Self.time(end))" + (end < start ? L("（隔天）") : "")
    }
}

extension ShowSchedule {
    private enum Keys: String, CodingKey { case mode, days, start, end }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        // Kept before there was a choice: those hide.
        mode = (try? values.decodeIfPresent(Mode.self, forKey: .mode)) ?? .show
        days = try values.decodeIfPresent(Set<Int>.self, forKey: .days) ?? Set(1...7)
        start = try values.decodeIfPresent(Int.self, forKey: .start) ?? 18 * 60
        end = try values.decodeIfPresent(Int.self, forKey: .end) ?? 23 * 60
    }

    /// Whether the window is to pause now rather than play.
    func pauses(at date: Date) -> Bool { mode == .play && !isActive(at: date) }
    /// Whether the window is to be put away now.
    func hides(at date: Date) -> Bool { mode == .show && !isActive(at: date) }
}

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

/// Keyboard shortcuts that work whichever app is in front. Carbon's hot keys need no
/// permission from the user, unlike watching every key press.
final class HotKeys {
    nonisolated(unsafe) private static var actions: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var handlerInstalled = false
    private var refs: [EventHotKeyRef] = []

    /// Replaces the registered shortcuts with these. An empty list turns them all off.
    /// Returns the ones that could not be had: another app, or macOS, holds the same keys.
    @discardableResult
    func register(_ list: [(Shortcut, () -> Void)]) -> Set<Shortcut> {
        unregister()
        Self.installHandler()
        var failed: Set<Shortcut> = []
        for (index, (shortcut, action)) in list.enumerated() {
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(shortcut.keyCode), shortcut.modifiers, EventHotKeyID(signature: 0x5054_484C, id: id), // "PTHL"
                GetApplicationEventTarget(), 0, &ref
            )
            if status == noErr, let ref {
                refs.append(ref)
                Self.actions[id] = action
            } else {
                failed.insert(shortcut)
                log(L("快捷鍵 %@ 無法使用，可能被其他 app 佔用了", shortcut.text))
            }
        }
        return failed
    }

    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        Self.actions = [:]
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async { HotKeys.actions[id.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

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

    /// The size a command enlarges the window to when it names none.
    var commandZoom: HoldZoom { config.holdZoom == .off ? .large : config.holdZoom }

    /// Shows the window larger for a while, as holding the mouse on it does, or with no time
    /// given until `endZoom()`: by a command, or a click on the window.
    func zoom(to size: HoldZoom, for seconds: TimeInterval?) {
        guard panel.isVisible, let cells = size.cells else { return }
        guard let seconds else {
            // Held with the mouse: it goes back when let go.
            if frameBeforeZoom != nil, zoomEnd == nil { return }
            log(L("[%@] 放大到 %@", config.name, size.title))
            zoomEnd?.cancel()
            // Never run; it marks the window as enlarged by a command.
            zoomEnd = DispatchWorkItem {}
            if frameBeforeZoom == nil { enlarge(to: cells) }
            zoomStays = frameBeforeZoom != nil
            return
        }
        // Something that enlarges for a while does not shrink a window meant to stay large.
        if zoomStays { return }
        if frameBeforeZoom != nil {
            // Held with the mouse: it goes back when let go.
            guard zoomEnd != nil else { return }
            // Already enlarged by a command or an event: it stays, and goes back later.
            log(L("[%@] 繼續放大，%@ 秒後復原", config.name, Int(seconds)))
        } else {
            log(L("[%@] 放大到 %@，%@ 秒後復原", config.name, size.title, Int(seconds)))
            enlarge(to: cells)
        }
        zoomEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.endZoom() }
        zoomEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
    }
}
