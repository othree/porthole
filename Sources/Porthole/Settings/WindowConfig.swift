import Foundation
import GridSnap
import Security

enum WindowLevelMode: String, Codable, CaseIterable {
    case floating, normal, desktop

    var title: String {
        switch self {
        case .floating: L("置頂")
        case .normal: L("一般##window-level")
        case .desktop: L("桌面層")
        }
    }
}

enum FillMode: String, Codable, CaseIterable {
    case fill, fit

    var title: String {
        switch self {
        case .fill: L("填滿（裁切）")
        case .fit: L("完整顯示")
        }
    }
}

/// How detailed a camera's stream is, among the ones its window has addresses for.
enum CameraDetail: String, Codable, CaseIterable {
    /// The smallest that covers the window.
    case auto
    /// One size above that.
    case higher
    /// The most detailed there is.
    case highest

    var step: Int {
        switch self {
        case .auto: 0
        case .higher: 1
        case .highest: Int.max
        }
    }

    var title: String {
        switch self {
        case .auto: L("依視窗大小")
        case .higher: L("高一級")
        case .highest: L("最高")
        }
    }
}

/// How large a window is shown while the mouse button is held down on it.
enum HoldZoom: String, Codable, CaseIterable {
    case off, medium, large, huge

    /// The sizes to choose from; "off" is only read from older settings.
    static let sizes: [HoldZoom] = [.medium, .large, .huge]

    /// The cells the enlarged window covers. Nil when holding does nothing.
    var cells: (columns: Int, rows: Int)? {
        switch self {
        case .off: nil
        case .medium: (4, 2)
        case .large: (6, 3)
        case .huge: (8, 4)
        }
    }

    var title: String {
        switch self {
        case .off: L("關閉##off")
        case .medium: "4×2"
        case .large: "6×3"
        case .huge: "8×4"
        }
    }
}

extension WidgetSize {
    var title: String {
        switch self {
        case .small: L("小")
        case .medium: L("中")
        case .large: L("大")
        case .extraLarge: L("特大")
        }
    }
}

/// Everything remembered about one video window, except its stream URL.
struct WindowConfig: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var widgetSize: WidgetSize = .medium
    var fillMode: FillMode = .fill
    var level: WindowLevelMode = .floating
    var hidden = false
    /// The user paused the window; it starts paused the next time too.
    var paused = false
    /// Show the window on every desktop (Space). Off: it stays on the desktop it was put on.
    var allDesktops = true
    /// Show the resolution and bitrate in a corner of the window.
    var showInfo = false
    /// Holding the mouse button down on the window shows it this large until the button is let go.
    var holdZoom: HoldZoom = .large
    /// The window is heard while it is shown larger, even when muted.
    var unmuteWhenLarge = false
    var cameraDetail: CameraDetail = .auto
    /// How often a picture from the web is fetched again; by default only when there is no copy on this Mac.
    var imageUpdate: ImageRefresh = .never
    /// How long each picture stays when the window goes through several.
    var slideInterval: SlideInterval = .tenSeconds
    /// Pictures in no set order, rather than as listed.
    var slideShuffle = false
    /// The screen the window was last on.
    var lastScreenID: String?
    /// Window position for each screen, keyed by the screen's UUID.
    var positions: [String: StickyPosition] = [:]
    /// What "open" opens, for whichever of the mouse actions is set to it.
    var doubleClick = DoubleClickAction()
    /// What a click, a double-click and a hold do.
    var onClick: MouseAction = .none
    var onDoubleClick: MouseAction = .open
    var onHold: MouseAction = .zoom
    /// Sound volume from 0 to 1, used while not muted. Only YouTube has sound so far.
    var volume: Double = 0.5
    /// Windows start silent.
    var muted = true
    /// The name the app filled in from the address. While `name` still equals it, a new address may rename the window.
    var autoName: String?
    /// For a window with several streams to choose from: the one last played.
    var selectedStream: String?
    /// Shown only at these times; nil is always.
    var schedule: ShowSchedule?
    /// What to do when the window's Protect camera sees something; nil does nothing.
    var protectReaction: ProtectReaction?
    /// The group the window is in, with its rules on playing and sound; nil is none.
    var group: UUID?

    /// The volume to actually play at.
    var effectiveVolume: Double { muted ? 0 : volume }

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    // Decoded by hand so that settings saved by an older version, without the newer
    // fields, still load instead of being thrown away.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        widgetSize = try values.decodeIfPresent(WidgetSize.self, forKey: .widgetSize) ?? .medium
        fillMode = try values.decodeIfPresent(FillMode.self, forKey: .fillMode) ?? .fill
        showInfo = try values.decodeIfPresent(Bool.self, forKey: .showInfo) ?? false
        holdZoom = (try? values.decodeIfPresent(HoldZoom.self, forKey: .holdZoom)) ?? .large
        unmuteWhenLarge = (try? values.decodeIfPresent(Bool.self, forKey: .unmuteWhenLarge)) ?? false
        cameraDetail = (try? values.decodeIfPresent(CameraDetail.self, forKey: .cameraDetail)) ?? .auto
        imageUpdate = (try? values.decodeIfPresent(ImageRefresh.self, forKey: .imageUpdate)) ?? .never
        slideInterval = (try? values.decodeIfPresent(SlideInterval.self, forKey: .slideInterval)) ?? .tenSeconds
        slideShuffle = (try? values.decodeIfPresent(Bool.self, forKey: .slideShuffle)) ?? false
        paused = try values.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        allDesktops = try values.decodeIfPresent(Bool.self, forKey: .allDesktops) ?? true
        level = try values.decodeIfPresent(WindowLevelMode.self, forKey: .level) ?? .floating
        hidden = try values.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        lastScreenID = try values.decodeIfPresent(String.self, forKey: .lastScreenID)
        positions = try values.decodeIfPresent([String: StickyPosition].self, forKey: .positions) ?? [:]
        doubleClick = try values.decodeIfPresent(DoubleClickAction.self, forKey: .doubleClick) ?? DoubleClickAction()
        onClick = (try? values.decodeIfPresent(MouseAction.self, forKey: .onClick)) ?? .none
        onDoubleClick = (try? values.decodeIfPresent(MouseAction.self, forKey: .onDoubleClick)) ?? .open
        // Before holding could do other things, a hold zoom size of "off" meant holding did nothing.
        onHold = (try? values.decodeIfPresent(MouseAction.self, forKey: .onHold)) ?? (holdZoom == .off ? .none : .zoom)
        if holdZoom == .off { holdZoom = .large }
        volume = try values.decodeIfPresent(Double.self, forKey: .volume) ?? 0.5
        // Settings from before there was a mute switch used a volume of zero for silence.
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? (volume == 0)
        selectedStream = try values.decodeIfPresent(String.self, forKey: .selectedStream)
        group = (try? values.decodeIfPresent(UUID.self, forKey: .group)) ?? nil
        autoName = try values.decodeIfPresent(String.self, forKey: .autoName)
        schedule = try? values.decodeIfPresent(ShowSchedule.self, forKey: .schedule)
        protectReaction = try? values.decodeIfPresent(ProtectReaction.self, forKey: .protectReaction)
        if volume == 0 {
            volume = 0.5
        }
    }
}
