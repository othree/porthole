import AppKit
import StreamSource
import SwiftUI
import UniformTypeIdentifiers

/// The settings window edits a copy of the windows; nothing changes until "儲存並連線".
final class SettingsModel: ObservableObject {
    /// Whether something is being dragged over the list of windows.
    @Published var dropTargeted = false
    /// The window being dragged in the sidebar.
    var dragging: UUID?
    /// The row given a background for a moment as its drag starts, so the picture of it that
    /// follows the pointer has one.
    @Published var dragLifted: UUID?
    /// Stands for a group's title among the rows a drop can be on; nil is an empty group's placeholder.
    static let headerRow = UUID()
    struct DropTarget: Equatable {
        var group: UUID?
        var row: UUID?
    }
    /// Where a window dragged in the sidebar would land; its group is highlighted.
    @Published var dropTarget: DropTarget?
    struct Item: Identifiable, Equatable {
        var id: UUID
        var name: String
        var url: String
        var doubleClick: DoubleClickAction
    }

    @Published var items: [Item] = []
    @Published var selection: UUID?
    @Published var message = ""
    /// Showing the general page rather than a window.
    @Published var showGeneral = false
    enum Tab { case source, display, mouse }
    @Published var tab = Tab.source
    /// The pages of the general settings, by the names PORTHOLE_SETTINGS_PAGE uses.
    enum GeneralTab: String { case windows = "general", shortcuts, connections, app }
    @Published var generalTab = GeneralTab.windows
    /// The saved settings of each window, for the options that take effect at once.
    @Published var configs: [UUID: WindowConfig] = [:]
    @Published var ytdlpBusy = false
    /// Nil until yt-dlp has answered, or when it cannot tell.
    @Published var ytdlpVersion: String?
    @Published var ytdlpChecked: String?
    // Protect: the account as typed, and the camera picker.
    @Published var protectHost = ProtectClient.shared.account.host
    @Published var protectKey = ProtectClient.shared.account.apiKey
    @Published var protectStatus = ""
    @Published var homeAssistantHost = HomeAssistantLink.shared.account.host
    @Published var homeAssistantUser = HomeAssistantLink.shared.account.username
    @Published var homeAssistantPassword = HomeAssistantLink.shared.account.password
    /// The window the camera picker fills in, while it is open.
    @Published var protectPickerFor: UUID?
    @Published var protectCameras: [ProtectCamera] = []
    @Published var protectPickerNote: String?
    @Published var protectBusy = false
    /// What the caches take on disk, as text; empty until measured.
    @Published var cacheSize = ""
    /// Applies a change to a window's saved settings and to the window itself. Set by the app.
    var updateWindow: (UUID, (inout WindowConfig) -> Void) -> Void = { _, _ in }
    var hotKeysChanged: () -> Void = {}
    var fullScreenOptionChanged: () -> Void = {}
    /// The app's language changed: the settings window is drawn again in it.
    var languageChanged: () -> Void = {}
    /// Quits and opens the app again.
    var relaunch: () -> Void = {}

    /// Groups, or a window's group, changed: who plays and who is heard is worked out again.
    var groupsChanged: () -> Void = {}

    /// The action whose shortcut is being recorded.
    @Published var recording: HotKeyAction?
    /// Shortcuts another app holds.
    @Published var failedShortcuts: Set<Shortcut> = []
    /// Said under the shortcuts after a key that cannot be one was pressed.
    @Published var recordingHint: String?
    var keyMonitor: Any?

    /// Names this window filled in by itself, so a later URL may replace them but never a name the user typed.
    var autoNames: [UUID: String] = [:]
    /// Each window's address before the latest edit.
    var previousURLs: [UUID: String] = [:]
    var titleLookups: [UUID: Task<Void, Never>] = [:]

    let store: SettingsStore
    /// Not published: it is filled in while the view is being drawn.
    private var profileLookups: [String: BrowserProfile.Lookup] = [:]
    /// The items as they are stored, to tell whether there is anything to save.
    private var savedItems: [Item] = []
    private var observer: NSObjectProtocol?
    private var protectObserver: NSObjectProtocol?
    private var homeAssistantObserver: NSObjectProtocol?
    private var mouseMonitor: Any?
    /// The row pressed in the sidebar, which shows its drag box only once the mouse moves:
    /// the list asks for what a row would carry as soon as it is pressed, click or drag.
    var pressedRow: UUID?

    /// Whether the name, address or double-click action of any window differs from what is stored.
    /// The settings window's title: the page it shows.
    var title: String {
        if showGeneral { return L("一般") }
        guard let item = items.first(where: { $0.id == selection }) else { return L("Porthole 設定") }
        return item.name.isEmpty ? L("未命名") : item.name
    }
    var titleChanged: ((String) -> Void)?

    var hasUnsavedChanges: Bool { items != savedItems }

    /// Called after saving, with the windows whose URL changed.
    private let onApply: (Set<UUID>) -> Void

    init(store: SettingsStore, onApply: @escaping (Set<UUID>) -> Void) {
        self.store = store
        self.onApply = onApply
        reload()
        // A press that moves is a drag: the box goes on the row then, before the drag starts
        // and the system takes its picture of the row. A press let go was a click, with no box.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            // Every press let go anywhere in the app passes here: most have nothing to do with a row.
            guard let self, pressedRow != nil || dragLifted != nil else { return event }
            if event.type == .leftMouseDragged, let id = pressedRow {
                pressedRow = nil
                dragLifted = id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    if self?.dragLifted == id { self?.dragLifted = nil }
                }
            } else if event.type == .leftMouseUp {
                pressedRow = nil
                if dragLifted != nil { dragLifted = nil }
            }
            return event
        }
        // The menus change the same settings; keep this window in step.
        observer = NotificationCenter.default.addObserver(forName: SettingsStore.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshConfigs()
        }
        protectObserver = NotificationCenter.default.addObserver(forName: ProtectClient.changed, object: nil, queue: .main) { [weak self] _ in
            self?.refreshProtectStatus()
        }
        refreshProtectStatus()
        homeAssistantObserver = NotificationCenter.default.addObserver(forName: HomeAssistantLink.changed, object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    deinit {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let homeAssistantObserver {
            NotificationCenter.default.removeObserver(homeAssistantObserver)
        }
        if let protectObserver {
            NotificationCenter.default.removeObserver(protectObserver)
        }
    }

    // MARK: - The list of windows

    /// Discards unsaved edits and shows what is stored.
    func reload() {
        items = store.windows.map { Item(id: $0.id, name: $0.name, url: store.url(for: $0.id), doubleClick: $0.doubleClick) }
        savedItems = items
        profileLookups = [:]
        autoNames = Dictionary(uniqueKeysWithValues: store.windows.compactMap { window in
            window.autoName.map { (window.id, $0) }
        })
        previousURLs = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.url) })
        protectHost = ProtectClient.shared.account.host
        protectKey = ProtectClient.shared.account.apiKey
        homeAssistantHost = HomeAssistantLink.shared.account.host
        homeAssistantUser = HomeAssistantLink.shared.account.username
        homeAssistantPassword = HomeAssistantLink.shared.account.password
        refreshConfigs()
        if !items.contains(where: { $0.id == selection }) {
            selection = items.first?.id
        }
        message = ""
    }

    func add() {
        let item = Item(id: UUID(), name: store.unusedName(among: items.map(\.name)), url: "", doubleClick: DoubleClickAction())
        items.append(item)
        showGeneral = false
        tab = .source
        selection = item.id
        message = ""
    }

    /// A new window holding links or files dropped on the list of windows. It is saved like one added with +.
    @discardableResult
    func addDropped(_ urls: [URL]) -> Bool {
        let result = Dropped.newWindow(urls)
        let refused = result.refused.isEmpty ? "" : L("這些無法加入：%@", result.refused.joined(separator: L("、")))
        guard !result.text.isEmpty else {
            message = refused
            return false
        }
        let name = result.name ?? store.unusedName(among: items.map(\.name))
        let item = Item(id: UUID(), name: name, url: result.text, doubleClick: DoubleClickAction())
        items.append(item)
        showGeneral = false
        tab = .source
        selection = item.id
        message = [L("已加入「%@」，按「儲存並連線」開始顯示", name), refused].filter { !$0.isEmpty }.joined(separator: " ")
        return true
    }

    /// A window saved elsewhere, such as one dropped on the menu bar icon, joins the list without undoing edits.
    func adopt(_ id: UUID) {
        guard !items.contains(where: { $0.id == id }), let window = store.window(id) else { return }
        let item = Item(id: id, name: window.name, url: store.url(for: id), doubleClick: window.doubleClick)
        items.append(item)
        savedItems.append(item)
        previousURLs[id] = item.url
        refreshConfigs()
    }

    func removeSelected() {
        guard let index = items.firstIndex(where: { $0.id == selection }) else { return }
        items.remove(at: index)
        selection = items.indices.contains(index) ? items[index].id : items.last?.id
        message = L("按「儲存並連線」後才會移除視窗")
    }

    // MARK: - What "open" opens, and saving

    /// Lets the user pick a text or Markdown file holding a list of streams.
    func chooseListFile(for id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.message = L("選擇串流清單檔案（.txt 或 .md，一行一個網址）")
        guard panel.runModal() == .OK, let url = panel.url,
              let index = items.firstIndex(where: { $0.id == id })
        else { return }
        items[index].url = url.path
    }

    /// Lets the user pick the app a double-click opens.
    func chooseApp(for id: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = L("選擇雙擊視窗時要開啟的 app")
        panel.prompt = L("選擇")
        guard panel.runModal() == .OK, let url = panel.url,
              let index = items.firstIndex(where: { $0.id == id })
        else { return }
        items[index].doubleClick.appPath = url.path
        // A profile belongs to one browser.
        items[index].doubleClick.profile = nil
    }

    /// Asks for the browser's profile file and remembers the list in it.
    /// A browser's profiles, read from disk once per app while the settings are open: the
    /// view asks on every redraw, which is every keystroke.
    func browserProfiles(forAppAt appPath: String?) -> BrowserProfile.Lookup {
        guard let appPath else { return BrowserProfile.Lookup() }
        if let known = profileLookups[appPath] { return known }
        let found = BrowserProfile.lookup(forAppAt: appPath)
        profileLookups[appPath] = found
        return found
    }

    func readBrowserProfiles(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        objectWillChange.send()
        profileLookups = [:]
        if let problem = BrowserProfile.readWithPermission(forAppAt: items[index].doubleClick.appPath) {
            message = problem
        }
    }

    func save() {
        for item in items {
            let url = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !StreamPlan.parse(url).isValid {
                selection = item.id
                let bad = StreamPlan.lines(in: url).filter { $0.kind == .invalid }.map { "\($0.number)" }
                let place = bad.isEmpty ? "" : L("第 %@ 行", bad.joined(separator: L("、")))
                message = L("「%@」的網址%@格式不正確，每個網址都應該以 rtsp:// 或 https:// 開頭", item.name, place)
                return
            }
        }

        var changed = Set<UUID>()
        let kept = Set(items.map(\.id))
        for window in store.windows where !kept.contains(window.id) {
            store.remove(window.id)
        }
        for item in items {
            let name = item.name.trimmingCharacters(in: .whitespaces)
            let url = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            var action = item.doubleClick
            action.argument = action.argument.trimmingCharacters(in: .whitespacesAndNewlines)
            // Remember that the name was filled in automatically, as long as it was not edited since.
            let autoName = autoNames[item.id] == name ? name : nil
            if store.window(item.id) == nil {
                var window = WindowConfig(id: item.id, name: name)
                window.doubleClick = action
                window.autoName = autoName
                store.add(window)
                changed.insert(item.id)
            } else {
                store.update(item.id) {
                    $0.name = name
                    $0.doubleClick = action
                    $0.autoName = autoName
                }
            }
            if store.url(for: item.id) != url {
                store.setURL(url, for: item.id)
                changed.insert(item.id)
            }
        }
        message = L("已儲存")
        savedItems = items
        onApply(changed)
        refreshConfigs()
    }
}
