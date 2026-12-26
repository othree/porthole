import Foundation
import GridSnap
import Security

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

    var defaultGridOnly: Bool {
        get { Preferences.defaultGridOnly }
        set { Preferences.defaultGridOnly = newValue }
    }

    /// Keeps every window in its cell when the grid changes.
    func movePositions(from old: GridSpec, to new: GridSpec) {
        for index in windows.indices {
            windows[index].positions = windows[index].positions.mapValues { $0.moved(from: old, to: new) }
        }
        saveWindows()
    }
}
