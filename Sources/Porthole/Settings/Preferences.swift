import Foundation
import GridSnap

/// Everything the app keeps in its preferences (UserDefaults), in one place: each value has
/// one name and one type here, and nothing else in the app touches UserDefaults.
///
/// Stream addresses are not here. They can hold a camera's access token and live in a
/// private file instead; see `AddressFile`.
enum Preferences {
    private static let store = UserDefaults.standard

    // MARK: Windows

    /// The saved windows, encoded. Nil on first launch.
    static var windows: Data? {
        get { store.data(forKey: "windows") }
        set { store.set(newValue, forKey: "windows") }
    }

    /// The windows paused by "pause all", which "resume all" starts again.
    static var pausedByAll: Set<UUID> {
        get { Set((store.stringArray(forKey: "pausedByAll") ?? []).compactMap(UUID.init)) }
        set { store.set(newValue.map(\.uuidString), forKey: "pausedByAll") }
    }

    /// The windows in the order they last took the sound, most recent first.
    static var soundOrder: [UUID] {
        get { (store.stringArray(forKey: "soundOrder") ?? []).compactMap(UUID.init) }
        set { store.set(newValue.map(\.uuidString), forKey: "soundOrder") }
    }

    // MARK: General options

    /// Groups of windows, each with its own rules on playing and sound.
    static var groups: [WindowGroup] {
        get { store.data(forKey: "groups").flatMap { try? JSONDecoder().decode([WindowGroup].self, from: $0) } ?? [] }
        set { store.set(try? JSONEncoder().encode(newValue), forKey: "groups") }
    }

    /// The windows in the order they were last played by hand, most recent first.
    static var playOrder: [UUID] {
        get { (store.stringArray(forKey: "playOrder") ?? []).compactMap(UUID.init) }
        set { store.set(newValue.map(\.uuidString), forKey: "playOrder") }
    }

    static var fadeSound: Bool {
        get { store.object(forKey: "fadeSound") as? Bool ?? true }
        set { store.set(newValue, forKey: "fadeSound") }
    }

    static var pauseWhenHidden: Bool {
        get { store.object(forKey: "pauseWhenHidden") as? Bool ?? true }
        set { store.set(newValue, forKey: "pauseWhenHidden") }
    }

    /// Only one window is heard at a time: the others yield their sound for now.
    static var oneSoundAtATime: Bool {
        get { store.object(forKey: "oneSoundAtATime") as? Bool ?? true }
        set { store.set(newValue, forKey: "oneSoundAtATime") }
    }

    /// Windows kept on top step behind another app's full-screen window.
    static var yieldToFullScreen: Bool {
        get { store.object(forKey: "yieldToFullScreen") as? Bool ?? true }
        set { store.set(newValue, forKey: "yieldToFullScreen") }
    }

    /// The app's keyboard shortcuts work whichever app is in front.
    static var hotKeysEnabled: Bool {
        get { store.object(forKey: "hotKeysEnabled") as? Bool ?? true }
        set { store.set(newValue, forKey: "hotKeysEnabled") }
    }

    /// Shortcuts changed from their defaults, by action. A null turns the action's shortcut off.
    static var hotKeys: [HotKeyAction: Shortcut?] {
        get {
            guard let data = store.data(forKey: "hotKeys"),
                  let saved = try? JSONDecoder().decode([String: Shortcut?].self, from: data) else { return [:] }
            return Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in
                HotKeyAction(rawValue: key).map { ($0, value) }
            })
        }
        set {
            let saved = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) })
            store.set(try? JSONEncoder().encode(saved), forKey: "hotKeys")
        }
    }

    static var snapEnabled: Bool {
        get { store.object(forKey: "snapEnabled") as? Bool ?? true }
        set { store.set(newValue, forKey: "snapEnabled") }
    }

    /// Use the built-in widget grid, whatever the widgets on the desktop measure.
    static var defaultGridOnly: Bool {
        get { store.bool(forKey: "defaultGridOnly") }
        set { store.set(newValue, forKey: "defaultGridOnly") }
    }

    /// The grid last measured from the desktop's widgets. Nil until there were any.
    static var measuredGrid: GridSpec? {
        get { store.data(forKey: "measuredGrid").flatMap { try? JSONDecoder().decode(GridSpec.self, from: $0) } }
        set { store.set(try? JSONEncoder().encode(newValue), forKey: "measuredGrid") }
    }

    // MARK: Things looked up, kept to save asking again

    /// A window's channels with their live streams as last fetched, encoded. Nil removes it.
    static func channelStreams(for window: UUID) -> Data? {
        store.data(forKey: "channelStreams.\(window.uuidString)")
    }

    static func setChannelStreams(_ data: Data?, for window: UUID) {
        store.set(data, forKey: "channelStreams.\(window.uuidString)")
    }

    /// The picture height found for each camera address, by a digest of the address.
    static var cameraHeights: [String: Int] {
        get { store.dictionary(forKey: "cameraHeights") as? [String: Int] ?? [:] }
        set { store.set(newValue, forKey: "cameraHeights") }
    }

    /// Stream addresses looked up for YouTube pages, encoded, by the page's address.
    static var streamLookups: Data? {
        get { store.data(forKey: "streamLookups") }
        set { store.set(newValue, forKey: "streamLookups") }
    }

    /// Titles looked up for list entries that were given no name, by the entry's text.
    static var streamTitles: [String: String] {
        get { store.dictionary(forKey: "streamTitles") as? [String: String] ?? [:] }
        set { store.set(newValue, forKey: "streamTitles") }
    }

    /// Each browser's profiles as last read, encoded, by the browser's bundle identifier.
    /// macOS keeps apps out of each other's data, so the list is read once with the user's
    /// say-so and remembered here.
    static var browserProfiles: Data? {
        get { store.data(forKey: "browserProfiles") }
        set { store.set(newValue, forKey: "browserProfiles") }
    }

    // MARK: yt-dlp

    /// When yt-dlp was last installed or checked for an update. The distant past if never.
    static var ytdlpLastUpdate: Date {
        get { Date(timeIntervalSince1970: store.double(forKey: "ytdlpLastUpdate")) }
        set { store.set(newValue.timeIntervalSince1970, forKey: "ytdlpLastUpdate") }
    }

    // MARK: Installing

    /// The user said no to moving the app to Applications; do not ask again.
    static var installDeclined: Bool {
        get { store.bool(forKey: "installDeclined") }
        set { store.set(newValue, forKey: "installDeclined") }
    }

    /// Set by the copy that installed the app, for the installed copy to switch
    /// "open at login" back on.
    static var restoreLoginItem: Bool {
        get { store.bool(forKey: "restoreLoginItem") }
        set { newValue ? store.set(true, forKey: "restoreLoginItem") : store.removeObject(forKey: "restoreLoginItem") }
    }
}
