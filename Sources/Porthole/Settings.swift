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

/// The saved windows and options. They are kept in the preferences (see `Preferences`);
/// stream addresses are kept apart in a private file (see `AddressFile`), because an
/// address is all it takes to watch a camera.
final class SettingsStore {
    static let shared = SettingsStore()
    private(set) var windows: [WindowConfig] = []
    /// Cached in memory so frequent reads (such as `SoundFocus`) do not decode JSON from UserDefaults.
    private var cachedGroups: [WindowGroup] = []
    private var urls: [String: String]?
    private var pendingSave: DispatchWorkItem?

    init() {
        cachedGroups = Preferences.groups
        if let data = Preferences.windows,
           let saved = try? JSONDecoder().decode([WindowConfig].self, from: data) {
            windows = saved
        } else {
            // First launch: start with one window. Carry over the URL of the single-window version.
            let first = WindowConfig(name: L("攝影機 1"))
            windows = [first]
            saveWindows()
            // Only before the addresses moved to a file, or the Keychain would ask on every fresh start.
            if AddressFile.read() == nil, let old = Keychain.read("manualURL"), !old.isEmpty {
                setURL(old, for: first.id)
                Keychain.write("", for: "manualURL")
            }
        }
    }

    func window(_ id: UUID) -> WindowConfig? {
        windows.first { $0.id == id }
    }

    func update(_ id: UUID, debounced: Bool = false, _ change: (inout WindowConfig) -> Void) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        change(&windows[index])
        if debounced {
            scheduleSaveWindows()
        } else {
            saveWindows()
        }
    }

    func add(_ window: WindowConfig) {
        windows.append(window)
        saveWindows()
    }

    func remove(_ id: UUID) {
        windows.removeAll { $0.id == id }
        saveWindows()
        setURL("", for: id)
    }

    /// A name not used by any window yet, such as "攝影機 3".
    func unusedName(among names: [String]? = nil) -> String {
        let taken = Set(names ?? windows.map(\.name))
        var number = taken.count + 1
        while taken.contains(L("攝影機 %@", number)) {
            number += 1
        }
        return L("攝影機 %@", number)
    }

    private func scheduleSaveWindows() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveWindows() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Writes any debounced window changes to disk immediately, e.g. before quitting.
    func flushPendingSave() {
        guard pendingSave != nil else { return }
        saveWindows()
    }

    private func saveWindows() {
        pendingSave?.cancel()
        pendingSave = nil
        Preferences.windows = try? JSONEncoder().encode(windows)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    // MARK: - Stream URLs

    func url(for id: UUID) -> String {
        // PORTHOLE_URL overrides the saved URLs, for testing against other streams.
        // Several URLs separated by commas go to the windows in order.
        if let override = TestHooks.setting("PORTHOLE_URL") {
            let list = override.split(separator: ",").map(String.init)
            let index = windows.firstIndex { $0.id == id } ?? 0
            return list.indices.contains(index) ? list[index] : list.last ?? ""
        }
        return loadURLs()[id.uuidString] ?? ""
    }

    func setURL(_ url: String, for id: UUID) {
        var all = loadURLs()
        if url.isEmpty {
            guard all.removeValue(forKey: id.uuidString) != nil else { return }
        } else {
            guard all[id.uuidString] != url else { return }
            all[id.uuidString] = url
        }
        urls = all
        AddressFile.write(all)
    }

    private func loadURLs() -> [String: String] {
        if let urls { return urls }
        var loaded: [String: String] = [:]
        if let saved = AddressFile.read() {
            loaded = saved
        } else {
            // First start since the addresses moved out of the Keychain: bring them over, once.
            if let text = Keychain.read("streams"),
               let decoded = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)) {
                loaded = decoded
                Keychain.write("", for: "streams")
            }
            // Written even when empty, so the Keychain is never asked again.
            AddressFile.write(loaded)
        }
        urls = loaded
        return loaded
    }

    // MARK: - Global

    /// Posted whenever a window's saved settings change.
    static let didChange = Notification.Name("PortholeSettingsDidChange")

    /// The windows paused by "pause all", which "resume all" starts again. Windows that
    /// were already paused are not in it, and stay paused.
    var pausedByAll: Set<UUID> {
        get { Preferences.pausedByAll }
        set { Preferences.pausedByAll = newValue }
    }

    var hotKeysEnabled: Bool {
        get { Preferences.hotKeysEnabled }
        set { Preferences.hotKeysEnabled = newValue }
    }

    /// The action's shortcut, or nil when it has none.
    func shortcut(for action: HotKeyAction) -> Shortcut? {
        if let changed = Preferences.hotKeys[action] { return changed }
        return action.defaultShortcut
    }

    /// Gives the action this shortcut, or none. A shortcut another action had is taken from it.
    func setShortcut(_ shortcut: Shortcut?, for action: HotKeyAction) {
        var saved = Preferences.hotKeys
        if let shortcut {
            for other in HotKeyAction.allCases where other != action && self.shortcut(for: other) == shortcut {
                saved[other] = .some(nil)
            }
        }
        saved[action] = shortcut == action.defaultShortcut ? nil : .some(shortcut)
        // The default is kept as no entry, so a later change of defaults reaches it.
        if saved[action] == nil { saved.removeValue(forKey: action) }
        Preferences.hotKeys = saved
    }

    func resetShortcuts() {
        Preferences.hotKeys = [:]
    }

    /// Fade the sound in and out on pause, play, mute and unmute, rather than cutting it.
    var fadeSound: Bool {
        get { Preferences.fadeSound }
        set { Preferences.fadeSound = newValue }
    }

    /// Pause windows that cannot be seen (another desktop, or covered) unless their sound is on.
    var pauseWhenHidden: Bool {
        get { Preferences.pauseWhenHidden }
        set { Preferences.pauseWhenHidden = newValue }
    }

    var oneSoundAtATime: Bool {
        get { Preferences.oneSoundAtATime }
        set { Preferences.oneSoundAtATime = newValue }
    }

    var groups: [WindowGroup] {
        get { cachedGroups }
        set {
            cachedGroups = newValue
            Preferences.groups = newValue
        }
    }

    /// The group the window is in, if it is in one that still exists.
    func group(of config: WindowConfig) -> WindowGroup? {
        config.group.flatMap { id in groups.first { $0.id == id } }
    }

    var yieldToFullScreen: Bool {
        get { Preferences.yieldToFullScreen }
        set { Preferences.yieldToFullScreen = newValue }
    }

    var snapEnabled: Bool {
        get { Preferences.snapEnabled }
        set { Preferences.snapEnabled = newValue }
    }
}

/// Where the stream addresses are kept: a file only this user can read.
///
/// They used to be in the Keychain. The Keychain ties its permission to the app's code
/// signature, and this app is signed ad hoc, so every new build counted as a different app
/// and macOS asked for the login password again. An address can hold a camera's access
/// token, which is why the file is private to the user rather than part of the ordinary settings.
enum AddressFile {
    private static let url = AppFolder.url.appendingPathComponent("streams.json")

    /// Nil when the file does not exist yet.
    static func read() -> [String: String]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func write(_ addresses: [String: String]) {
        guard let data = try? JSONEncoder().encode(addresses) else { return }
        PrivateFile.write(data, to: url)
    }
}

/// A file in the app folder that only this user can read.
enum PrivateFile {
    /// Makes a folder, and the files in it, readable by this user only: for ones earlier versions wrote openly.
    static func tighten(_ folder: URL) {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return }
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent(name).path)
        }
    }

    static func write(_ data: Data, to url: URL) {
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Created private from the start, then replaced in one step.
        let temporary = folder.appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent)-\(UUID().uuidString)")
        guard files.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if (try? files.replaceItemAt(url, withItemAt: temporary)) == nil {
            try? files.removeItem(at: temporary)
        }
    }
}

/// Only used to bring over addresses saved by earlier versions.
enum Keychain {
    /// A build run outside the app bundle gets its own items, so tests never touch the real ones.
    private static let service = Bundle.main.bundleIdentifier ?? "local.porthole.dev"

    static func read(_ account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Removes every item the app stored, whatever its account.
    static func removeAll() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
    }

    /// Stores the value; an empty value removes the item.
    static func write(_ value: String, for account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        guard !value.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
