import Foundation
import GridSnap
import Security

enum WindowLevelMode: String, Codable, CaseIterable {
    case floating, normal, desktop

    var title: String {
        switch self {
        case .floating: "置頂"
        case .normal: "一般"
        case .desktop: "桌面層"
        }
    }
}

enum FillMode: String, Codable, CaseIterable {
    case fill, fit

    var title: String {
        switch self {
        case .fill: "填滿（裁切）"
        case .fit: "完整顯示"
        }
    }
}

extension WidgetSize {
    var title: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        case .extraLarge: "特大"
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
    /// The screen the window was last on.
    var lastScreenID: String?
    /// Window position for each screen, keyed by the screen's UUID.
    var positions: [String: StickyPosition] = [:]
    /// What a double-click on the window opens.
    var doubleClick = DoubleClickAction()
    /// Sound volume from 0 to 1, used while not muted. Only YouTube has sound so far.
    var volume: Double = 0.5
    /// Windows start silent.
    var muted = true
    /// The name the app filled in from the address. While `name` still equals it, a new address may rename the window.
    var autoName: String?
    /// For a window with several streams to choose from: the one last played.
    var selectedStream: String?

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
        paused = try values.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        allDesktops = try values.decodeIfPresent(Bool.self, forKey: .allDesktops) ?? true
        level = try values.decodeIfPresent(WindowLevelMode.self, forKey: .level) ?? .floating
        hidden = try values.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        lastScreenID = try values.decodeIfPresent(String.self, forKey: .lastScreenID)
        positions = try values.decodeIfPresent([String: StickyPosition].self, forKey: .positions) ?? [:]
        doubleClick = try values.decodeIfPresent(DoubleClickAction.self, forKey: .doubleClick) ?? DoubleClickAction()
        volume = try values.decodeIfPresent(Double.self, forKey: .volume) ?? 0.5
        // Settings from before there was a mute switch used a volume of zero for silence.
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? (volume == 0)
        selectedStream = try values.decodeIfPresent(String.self, forKey: .selectedStream)
        autoName = try values.decodeIfPresent(String.self, forKey: .autoName)
        if volume == 0 {
            volume = 0.5
        }
    }
}

/// Preferences live in UserDefaults. Stream URLs live in the Keychain, because a URL is
/// all it takes to watch the camera. All URLs share one Keychain item so macOS asks for
/// access once, not once per window.
final class SettingsStore {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard
    private(set) var windows: [WindowConfig] = []
    private var urls: [String: String]?

    init() {
        if let data = defaults.data(forKey: "windows"),
           let saved = try? JSONDecoder().decode([WindowConfig].self, from: data) {
            windows = saved
        } else {
            // First launch: start with one window. Carry over the URL of the single-window version.
            let first = WindowConfig(name: "攝影機 1")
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

    func update(_ id: UUID, _ change: (inout WindowConfig) -> Void) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        change(&windows[index])
        saveWindows()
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
        while taken.contains("攝影機 \(number)") {
            number += 1
        }
        return "攝影機 \(number)"
    }

    private func saveWindows() {
        defaults.set(try? JSONEncoder().encode(windows), forKey: "windows")
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    // MARK: - Stream URLs

    func url(for id: UUID) -> String {
        // PORTHOLE_URL overrides the saved URLs, for testing against other streams.
        // Several URLs separated by commas go to the windows in order.
        if let override = ProcessInfo.processInfo.environment["PORTHOLE_URL"] {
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
        get { Set((defaults.stringArray(forKey: "pausedByAll") ?? []).compactMap(UUID.init)) }
        set { defaults.set(newValue.map(\.uuidString), forKey: "pausedByAll") }
    }

    /// Pause windows that cannot be seen (another desktop, or covered) unless their sound is on.
    var pauseWhenHidden: Bool {
        get { defaults.object(forKey: "pauseWhenHidden") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "pauseWhenHidden") }
    }

    var snapEnabled: Bool {
        get { defaults.object(forKey: "snapEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "snapEnabled") }
    }
}

/// Where the stream addresses are kept: a file only this user can read.
///
/// They used to be in the Keychain. The Keychain ties its permission to the app's code
/// signature, and this app is signed ad hoc, so every new build counted as a different app
/// and macOS asked for the login password again. An address can hold a camera's access
/// token, which is why the file is private to the user rather than part of the ordinary settings.
enum AddressFile {
    private static let url: URL = {
        let name = Bundle.main.bundleIdentifier == nil ? "Porthole-dev" : "Porthole"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name).appendingPathComponent("streams.json")
    }()

    /// Nil when the file does not exist yet.
    static func read() -> [String: String]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func write(_ addresses: [String: String]) {
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(addresses) else { return }
        // Created private from the start, then replaced in one step.
        let temporary = folder.appendingPathComponent(".streams-\(UUID().uuidString)")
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
