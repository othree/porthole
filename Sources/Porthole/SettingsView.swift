import StreamSource
import GridSnap
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The settings window edits a copy of the windows; nothing changes until "儲存並連線".
/// A window dragged within the settings' sidebar, to put it in another group.
enum WindowRef {
    static let type = UTType(exportedAs: "local.porthole.window-ref", conformingTo: .data)

    static func provider(_ id: UUID) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(id.uuidString.utf8), nil)
            return nil
        }
        return provider
    }
}

/// Links, pictures, folders and list files dropped on the sidebar, each becoming a new window.
/// A window dragged within the sidebar is not one of them: between rows it is not taken at all.
struct AddDrop: DropDelegate {
    let model: SettingsModel
    private static let types: [UTType] = [.fileURL, .url]

    func validateDrop(info: DropInfo) -> Bool {
        !info.hasItemsConforming(to: [WindowRef.type]) && info.hasItemsConforming(to: Self.types)
    }

    func dropEntered(info: DropInfo) { model.dropTargeted = true }
    func dropExited(info: DropInfo) { model.dropTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        model.dropTargeted = false
        let providers = info.itemProviders(for: Self.types)
        guard !providers.isEmpty else { return false }
        let found = Found()
        let loading = DispatchGroup()
        for (index, provider) in providers.enumerated() {
            loading.enter()
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                if let url = object as? URL { found.add(url, at: index) }
                loading.leave()
            }
        }
        loading.notify(queue: .main) { [model] in
            _ = model.addDropped(found.urls)
        }
        return true
    }

    /// The addresses loaded so far, kept in the order they were dropped in.
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var byIndex: [Int: URL] = [:]
        func add(_ url: URL, at index: Int) { lock.withLock { byIndex[index] = url } }
        var urls: [URL] { lock.withLock { byIndex.sorted { $0.key < $1.key }.map(\.value) } }
    }
}

/// Where a dragged window lands in the sidebar: its group, or none. Dropping it where it already
/// is does nothing, and the pointer says so rather than offering to add.
struct GroupDrop: DropDelegate {
    let group: UUID?
    /// The row the drop is on, `SettingsModel.headerRow` for the group's title, or nil for an empty group's placeholder.
    let row: UUID?
    let model: SettingsModel

    private var moves: Bool {
        guard let id = model.dragging else { return false }
        return model.groupID(of: id) != group
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [WindowRef.type])
    }

    func dropEntered(info: DropInfo) {
        // The drag has started, so its picture of the row is taken: the row can lose its box now.
        model.dragLifted = nil
        model.dropTarget = moves ? SettingsModel.DropTarget(group: group, row: row) : nil
    }

    /// Only the row that set the highlight clears it: moving to the next row of the same
    /// group may tell that row it was entered before telling this one it was left.
    func dropExited(info: DropInfo) {
        if model.dropTarget?.row == row, model.dropTarget?.group == group { model.dropTarget = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if model.dragLifted != nil { model.dragLifted = nil }
        return DropProposal(operation: moves ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            model.dragging = nil
            model.dropTarget = nil
        }
        guard moves, let id = model.dragging else { return false }
        return model.move(id, to: group)
    }
}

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
    @Published private(set) var configs: [UUID: WindowConfig] = [:]
    @Published private(set) var ytdlpBusy = false
    /// Nil until yt-dlp has answered, or when it cannot tell.
    @Published private(set) var ytdlpVersion: String?
    @Published private(set) var ytdlpChecked: String?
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

    var language: Binding<AppLanguage> {
        Binding(
            get: { AppLanguage.current },
            set: { [self] value in
                guard value != AppLanguage.current else { return }
                AppLanguage.choose(value)
                languageChanged()
            }
        )
    }

    /// Groups, or a window's group, changed: who plays and who is heard is worked out again.
    var groupsChanged: () -> Void = {}

    // MARK: - Groups

    var groups: [WindowGroup] { store.groups }

    /// The group the window is in, if it still exists.
    func groupID(of id: UUID) -> UUID? {
        configs[id].flatMap { store.group(of: $0)?.id }
    }

    @discardableResult
    func addGroup() -> UUID {
        objectWillChange.send()
        let names = Set(store.groups.map(\.name))
        let number = ((store.groups.count + 1)...).first { !names.contains(L("群組 %@", $0)) } ?? 1
        let group = WindowGroup(name: L("群組 %@", number))
        store.groups.append(group)
        groupsChanged()
        return group.id
    }

    /// Picked in a window's group menu: makes a group and puts the window in it.
    static let newGroupTag = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    /// Removes the group; its windows are then in none.
    func removeGroup(_ id: UUID) {
        objectWillChange.send()
        store.groups.removeAll { $0.id == id }
        for config in store.windows where config.group == id {
            updateWindow(config.id) { $0.group = nil }
        }
        refreshConfigs()
        groupsChanged()
    }

    func groupBinding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<WindowGroup, Value>) -> Binding<Value> {
        Binding(
            get: { [self] in (store.groups.first { $0.id == id } ?? WindowGroup(id: id, name: ""))[keyPath: keyPath] },
            set: { [self] value in
                objectWillChange.send()
                guard let index = store.groups.firstIndex(where: { $0.id == id }) else { return }
                store.groups[index][keyPath: keyPath] = value
                // A name changes nothing about who plays or is heard.
                if keyPath != \WindowGroup.name { groupsChanged() }
            }
        )
    }

    /// Puts a saved window in a group, or in none. Returns whether it moved.
    func move(_ id: UUID, to group: UUID?) -> Bool {
        guard configs[id] != nil else {
            message = L("先按「儲存並連線」，才能把新視窗放進群組")
            return false
        }
        guard groupID(of: id) != group else { return false }
        windowGroupBinding(id).wrappedValue = group
        return true
    }

    /// The window's group, for the picker on its Display page.
    func windowGroupBinding(_ id: UUID) -> Binding<UUID?> {
        Binding(
            get: { [self] in groupID(of: id) },
            set: { [self] value in
                let value = value == Self.newGroupTag ? addGroup() : value
                updateWindow(id) { $0.group = value }
                refreshConfigs()
                groupsChanged()
            }
        )
    }

    // MARK: - Options that take effect at once

    /// A symbol for what a window shows, for the sidebar.
    func symbol(for item: Item) -> String {
        switch StreamPlan.parse(item.url) {
        case .single(.rtsp): "video"
        case .single(.youtube): "play.rectangle"
        case .single(.web): "globe"
        case .single(.image): "photo"
        case .channel: "dot.radiowaves.left.and.right"
        case .file(let url) where StreamPlan.isFolder(url): "photo.on.rectangle"
        case .list, .file: "list.bullet.rectangle"
        case .single: "rectangle.dashed"
        }
    }

    /// Whether the window's address has a picture from the web, which the refresh setting is for.
    func showsWebImage(_ id: UUID) -> Bool {
        func web(_ source: StreamSource) -> Bool {
            switch source {
            case .image(let url): !url.isFileURL
            // An address without a picture's file type that turned out to be one.
            case .web(let url): ImageCache.has(url)
            default: false
            }
        }
        switch StreamPlan.parse(store.url(for: id)) {
        case .single(let source): return web(source)
        case .list(let entries): return entries.contains { web($0.source) }
        case .file(let url): return !StreamPlan.isFolder(url)
        case .channel: return false
        }
    }

    /// Whether the window can go through several pictures: a folder, or a list with pictures in it.
    func showsSlideshow(_ id: UUID) -> Bool {
        switch StreamPlan.parse(store.url(for: id)) {
        // A list file may hold pictures too.
        case .file: return true
        case .list(let entries): return entries.contains { if case .image = $0.source { true } else { false } }
        case .single, .channel: return false
        }
    }

    func refreshConfigs() {
        configs = Dictionary(uniqueKeysWithValues: store.windows.map { ($0.id, $0) })
    }

    func binding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<WindowConfig, Value>) -> Binding<Value> {
        Binding(
            get: { [self] in (configs[id] ?? WindowConfig(id: id, name: ""))[keyPath: keyPath] },
            set: { [self] value in
                updateWindow(id) { $0[keyPath: keyPath] = value }
                refreshConfigs()
            }
        )
    }

    /// For a switch that reads the opposite way round from what is stored.
    func binding(_ id: UUID, _ keyPath: WritableKeyPath<WindowConfig, Bool>, inverted: Bool) -> Binding<Bool> {
        let plain = binding(id, keyPath)
        return Binding(get: { plain.wrappedValue != inverted }, set: { plain.wrappedValue = $0 != inverted })
    }

    func generalBinding(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Bool>, then: (() -> Void)? = nil) -> Binding<Bool> {
        Binding(
            get: { [self] in store[keyPath: keyPath] },
            set: { [self] value in
                objectWillChange.send()
                store[keyPath: keyPath] = value
                then?()
            }
        )
    }

    var hotKeysEnabled: Bool { store.hotKeysEnabled }

    // MARK: Recording a shortcut

    /// The action whose shortcut is being recorded.
    @Published private(set) var recording: HotKeyAction?
    /// Shortcuts another app holds.
    @Published var failedShortcuts: Set<Shortcut> = []
    /// Said under the shortcuts after a key that cannot be one was pressed.
    @Published private(set) var recordingHint: String?
    private var keyMonitor: Any?

    func shortcut(for action: HotKeyAction) -> Shortcut? { store.shortcut(for: action) }

    func startRecording(_ action: HotKeyAction) {
        stopRecording()
        recording = action
        recordingHint = nil
        // The app's own shortcuts let go of their keys, so pressing one records it.
        hotKeysChanged()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recordKey(event)
            return nil
        }
    }

    func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard recording != nil else { return }
        recording = nil
        hotKeysChanged()
    }

    private func recordKey(_ event: NSEvent) {
        guard let action = recording else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Escape alone stops recording; delete alone takes the shortcut away.
        if flags.isEmpty, Int(event.keyCode) == kVK_Escape { return stopRecording() }
        if flags.isEmpty, [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode)) {
            setShortcut(nil, for: action)
            return stopRecording()
        }
        guard let shortcut = Shortcut(event: event) else {
            recordingHint = L("要加上 ⌘、⌥ 或 ⌃ 其中一個（F1–F20 可以單獨使用）")
            return
        }
        setShortcut(shortcut, for: action)
        stopRecording()
    }

    func setShortcut(_ shortcut: Shortcut?, for action: HotKeyAction) {
        objectWillChange.send()
        store.setShortcut(shortcut, for: action)
        hotKeysChanged()
    }

    func resetShortcuts() {
        objectWillChange.send()
        store.resetShortcuts()
        hotKeysChanged()
    }

    var canLaunchAtLogin: Bool { Bundle.main.bundleIdentifier != nil }
    var launchAtLogin: Bool { canLaunchAtLogin && SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) {
        objectWillChange.send()
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            message = L("登入時啟動設定失敗：%@", error.localizedDescription)
        }
    }

    var ytdlpInstalled: Bool { YTDLP.shared.locate() != nil }

    func measureCaches() {
        DispatchQueue.global(qos: .utility).async {
            let text = Uninstaller.text(Uninstaller.size(of: Uninstaller.cacheFolders))
            DispatchQueue.main.async { self.cacheSize = text }
        }
    }

    func clearCaches() {
        Uninstaller.clearCaches { [weak self] _ in self?.measureCaches() }
    }

    func uninstall() {
        Uninstaller.confirmAndUninstall { (NSApp.delegate as? AppDelegate)?.prepareForUninstall() }
    }

    var ytdlpStatus: String {
        if ytdlpBusy { return L("處理中…") }
        guard let tool = YTDLP.shared.locate() else { return L("尚未安裝") }
        return YTDLP.shared.isManaged ? L("已安裝（app 自己的副本）") : L("使用系統的 %@", tool.path)
    }

    /// Reads yt-dlp's version and when it was last checked for an update.
    func refreshYTDLP() {
        let checked = Preferences.ytdlpLastUpdate
        ytdlpChecked = checked.timeIntervalSince1970 > 0
            ? DateFormatter.localizedString(from: checked, dateStyle: .medium, timeStyle: .short) : nil
        YTDLP.shared.version { [weak self] in self?.ytdlpVersion = $0 }
    }

    func installOrUpdateYTDLP() {
        ytdlpBusy = true
        if ytdlpInstalled {
            YTDLP.shared.update { [weak self] succeeded in
                self?.ytdlpBusy = false
                self?.refreshYTDLP()
                self?.message = succeeded ? L("yt-dlp 已是最新或已更新") : L("yt-dlp 沒有更新，詳細原因請看「除錯訊息」")
            }
        } else {
            YTDLP.shared.install { [weak self] error in
                self?.ytdlpBusy = false
                self?.refreshYTDLP()
                self?.message = error.map { L("yt-dlp 安裝失敗：%@", $0) } ?? L("yt-dlp 已安裝")
            }
        }
    }

    /// Names this window filled in by itself, so a later URL may replace them but never a name the user typed.
    private var autoNames: [UUID: String] = [:]
    /// Each window's address before the latest edit.
    private var previousURLs: [UUID: String] = [:]
    private var titleLookups: [UUID: Task<Void, Never>] = [:]

    private let store: SettingsStore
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

    // MARK: - Automatic names

    /// Whether the name is still one the app made up, and so may be replaced.
    private func hasPlaceholderName(_ item: Item) -> Bool {
        let name = item.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == autoNames[item.id]
            || isNumberedName(name)
    }

    /// A name such as "攝影機 3", in the language the app made it in.
    private func isNumberedName(_ name: String) -> Bool {
        let parts = L("攝影機 %@", "\u{1}").components(separatedBy: "\u{1}")
        guard parts.count == 2, name.hasPrefix(parts[0]), name.hasSuffix(parts[1]),
              name.count > parts[0].count + parts[1].count else { return false }
        let middle = name.dropFirst(parts[0].count).dropLast(parts[1].count)
        return middle.allSatisfy(\.isNumber)
    }

    private func setAutoName(_ name: String, for id: UUID, ifURLIs url: String) {
        guard !name.isEmpty, let index = items.firstIndex(where: { $0.id == id }),
              items[index].url == url, hasPlaceholderName(items[index])
        else { return }
        items[index].name = name
        autoNames[id] = name
    }

    /// Called when a window's address changes: a YouTube address names the window after the
    /// video (or the channel, for a channel's live page) unless the user already named it.
    func urlChanged(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let url = item.url
        let previous = previousURLs[id] ?? ""
        // Nothing was typed: the view only moved to another window.
        guard url != previous else { return }
        previousURLs[id] = url
        titleLookups[id]?.cancel()

        titleLookups[id] = Task { @MainActor [weak self] in
            // Wait for the typing or pasting to settle.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            // A window named before the app kept track: if the name is what the old address
            // would have produced, it was filled in automatically and may be replaced.
            let typed = item.name.trimmingCharacters(in: .whitespaces)
            if !self.hasPlaceholderName(item) {
                // Earlier versions named a channel's window after the handle in its address.
                if Self.handleName(for: previous) == typed || Self.handleName(for: url) == typed {
                    self.autoNames[id] = typed
                } else if let old = await Self.automaticName(for: previous), old == typed {
                    self.autoNames[id] = old
                }
            }
            guard !Task.isCancelled, let current = self.items.first(where: { $0.id == id }),
                  self.hasPlaceholderName(current), let name = await Self.automaticName(for: url),
                  !Task.isCancelled
            else { return }
            self.setAutoName(name, for: id, ifURLIs: url)
        }
    }

    /// Whether the address is one a name can be taken from.
    func canNameFromURL(_ id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        switch StreamPlan.parse(item.url) {
        case .channel, .single(.youtube): return true
        default: return false
        }
    }

    /// Replaces the name with the one the address suggests, whatever the name was. From then
    /// on the name follows the address again.
    func nameFromURL(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let url = item.url
        titleLookups[id]?.cancel()
        titleLookups[id] = Task { @MainActor [weak self] in
            let name = await Self.automaticName(for: url)
            guard let self, let index = self.items.firstIndex(where: { $0.id == id }), self.items[index].url == url else { return }
            guard let name, !name.isEmpty else {
                self.message = L("查不到這個網址的標題")
                return
            }
            self.items[index].name = name
            self.autoNames[id] = name
        }
    }

    /// The handle in a channel address, which is what windows used to be named after.
    private static func handleName(for url: String) -> String? {
        switch StreamPlan.parse(url) {
        case .channel(let channel): return channel.name
        case .single(.youtube(_, let page)): return StreamSource.youtubeHandle(inPage: page)
        default: return nil
        }
    }

    /// The name YouTube shows for an address: a video's title, or the channel's name for a
    /// channel and for a channel's live page. Nil for anything else, or when it cannot be fetched.
    private static func automaticName(for url: String) async -> String? {
        let plan = StreamPlan.parse(url)
        if case .channel(let channel) = plan {
            return await pageTitle(of: channel.home)
        }
        guard case .single(.youtube(_, let page)) = plan else { return nil }
        guard let lookup = StreamSource.youtubeTitleLookupURL(forPage: page) else {
            // ".../live": named after the channel, since the stream on it changes.
            return await pageTitle(of: page.deletingLastPathComponent())
        }
        guard let (data, response) = try? await URLSession.shared.data(from: lookup),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = object["title"] as? String
        else { return nil }
        return StreamSource.windowName(fromTitle: title)
    }

    /// The title a YouTube page announces for itself, which for a channel is the channel's name.
    private static func pageTitle(of page: URL) async -> String? {
        var request = URLRequest(url: page, timeoutInterval: 15)
        // Without a browser's name YouTube answers with a page that has no title in it.
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let pattern = try? Regex(#"<meta property="og:title" content="([^"]*)""#),
              let match = html.firstMatch(of: pattern), let found = match[1].substring
        else { return nil }
        var title = String(found)
        for (entity, character) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            title = title.replacingOccurrences(of: entity, with: character)
        }
        let name = StreamSource.windowName(fromTitle: title)
        return name.isEmpty ? nil : name
    }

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

/// The system's round question mark, which shows its help beside it.
private struct HelpButton<Help: View>: View {
    @ViewBuilder let help: Help
    @State private var shown = false

    var body: some View {
        HelpLink { shown.toggle() }
            .controlSize(.small)
            .popover(isPresented: $shown, arrowEdge: .trailing) {
                help
                    .padding(16)
                    .frame(width: 360)
            }
    }
}

/// The tabs above a page of the settings: the same place, and the same room below, on every page.
private struct TabBar: ViewModifier {
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: width)
            .frame(maxWidth: .infinity)
            // Below too, so what scrolls does not run up against the tabs.
            .padding(.vertical, 12)
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                detail
                // Only the Source page and what "open" opens wait to be saved. Elsewhere the bar is
                // there only when a window still has changes, or when there is something to say.
                if (!model.showGeneral && model.tab == .source) || model.hasUnsavedChanges || !model.message.isEmpty {
                    Divider()
                    saveBar
                }
            }
        }
        .onChange(of: model.title, initial: true) { _, title in model.titleChanged?(title) }
        // PORTHOLE_SETTINGS_HEIGHT makes it taller in test builds, to see whole pages in a screenshot.
        .frame(width: 680, height: TestHooks.value("PORTHOLE_SETTINGS_HEIGHT").flatMap(Double.init) ?? 560)
    }

    private var saveBar: some View {
        HStack {
            Text(model.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            if (!model.showGeneral && model.tab == .source) || model.hasUnsavedChanges {
                Button(L("儲存並連線")) { model.save() }
                    .keyboardShortcut(.defaultAction)
                    // Only the name, address and double-click action wait for this button.
                    .disabled(!model.hasUnsavedChanges)
                    .help(model.hasUnsavedChanges ? L("儲存名稱、網址和開啟項目的修改") : L("沒有需要儲存的修改。「一般」「顯示」頁的選項和滑鼠動作會立刻生效"))
            }
        }
        .padding(12)
    }

    /// What the sidebar can have selected.
    private enum Page: Hashable {
        case general
        case window(UUID)
    }

    /// The model keeps "general or a window" as two values; the sidebar list wants one.
    private var page: Binding<Page?> {
        Binding(
            get: { model.showGeneral ? .general : model.selection.map(Page.window) },
            set: { page in
                // What was said about the page being left does not belong on the next one.
                if page != nil { model.message = "" }
                switch page {
                case .general:
                    model.showGeneral = true
                    model.selection = nil
                case .window(let id):
                    model.showGeneral = false
                    model.selection = id
                case nil:
                    break
                }
            }
        )
    }

    /// A sidebar row with its symbol in a column of fixed width, so the names line up and
    /// have some air between symbol and text.
    /// A selected row is filled with the accent colour, so its icon turns white to stay visible.
    private func sidebarRow(_ title: String, symbol: String, tag: Page) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
                .foregroundStyle(page.wrappedValue == tag ? Color.white : Color.accentColor)
                .frame(width: 22, alignment: .center)
            Text(title)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        // Room before the symbol, kept at rest too, so the box a dragged row shows has a margin
        // there: the picture of the row is cut where this room starts.
        .padding(.leading, 6)
    }

    /// The windows in a group, or in none, in the sidebar. A window dragged onto one of them, or onto
    /// the placeholder of an empty group, moves into that group.
    @ViewBuilder
    private func windowRows(group: UUID?) -> some View {
        let members = model.items.filter { model.groupID(of: $0.id) == group }
        ForEach(members) { item in
            let lifted = model.dragLifted == item.id
            sidebarRow(item.name.isEmpty ? L("未命名") : item.name, symbol: model.symbol(for: item), tag: .window(item.id))
                // A box around the row while its drag starts, so the picture the system takes of the
                // row has one. It is drawn outwards from the row and takes no room of its own: room
                // that came and went with the box made the row jump under the pointer.
                // The picture is cut at the edges of the row's cell, so the box has to stay inside:
                // the cell is taller than the row by more than the box needs, the symbol's column
                // already leaves some air at the left, where the cell starts, and the room kept
                // free at the right below holds the box there when a long name fills the row.
                .background {
                    if lifted {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
                            .padding(.trailing, -6)
                            .padding(.vertical, -3)
                    }
                }
                // Always there, lifted or not, so nothing moves when the box shows.
                .padding(.trailing, 6)
                // The whole row, not only its words, takes a dragged window.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // The list's own way to drag a row: unlike onDrag, it leaves a click to select the row,
                // and the system draws the row as it follows the pointer, sharp on any screen.
                .itemProvider {
                    model.dragging = item.id
                    model.pressedRow = item.id
                    return WindowRef.provider(item.id)
                }
                .listRowBackground(dropHighlight(group))
                .onDrop(of: [WindowRef.type], delegate: GroupDrop(group: group, row: item.id, model: model))
                .tag(Page.window(item.id))
        }
        if members.isEmpty, !model.groups.isEmpty {
            // A box of its own size, so there is room to drop a window into an empty group.
            Text(L("把視窗拖到這裡"))
                .font(.callout)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                )
                .padding(.leading, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .listRowBackground(dropHighlight(group))
                .onDrop(of: [WindowRef.type], delegate: GroupDrop(group: group, row: nil, model: model))
                .selectionDisabled()
        }
    }

    /// A group's title, which also takes a window dragged onto it.
    private func groupHeader(_ title: String, group: UUID?) -> some View {
        Text(title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onDrop(of: [WindowRef.type], delegate: GroupDrop(group: group, row: SettingsModel.headerRow, model: model))
    }

    /// Behind the whole of the group a dragged window would move into: the rows' own
    /// backgrounds, which touch, so the group shows as one block.
    private func dropHighlight(_ group: UUID?) -> AnyView? {
        guard let target = model.dropTarget, target.group == group else { return nil }
        return AnyView(
            Rectangle()
                .fill(Color.accentColor.opacity(0.2))
                .padding(.horizontal, 10)
        )
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: page) {
                sidebarRow(L("一般"), symbol: "gearshape", tag: .general)
                    .tag(Page.general)
                Section {
                    windowRows(group: nil)
                } header: {
                    groupHeader(L("視窗"), group: nil)
                }
                ForEach(model.groups) { group in
                    Section {
                        windowRows(group: group.id)
                    } header: {
                        groupHeader(group.name.isEmpty ? L("未命名群組") : group.name, group: group.id)
                    }
                }
            }
            .listStyle(.sidebar)
            .onDrop(of: [.fileURL, .url, WindowRef.type], delegate: AddDrop(model: model))
            .overlay {
                if model.dropTargeted {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .help(L("把網址、圖片、資料夾或清單檔案拖到這裡，新增一個視窗"))
            Divider()
            HStack(spacing: 2) {
                Button { model.add() } label: {
                    Image(systemName: "plus").frame(width: 22, height: 20)
                }
                .help(L("新增視窗"))
                .accessibilityLabel(L("新增視窗"))
                Button { model.removeSelected() } label: {
                    Image(systemName: "minus").frame(width: 22, height: 20)
                }
                .help(L("移除選取的視窗"))
                .accessibilityLabel(L("移除選取的視窗"))
                .disabled(model.selection == nil)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: 190)
    }

    @ViewBuilder
    private var detail: some View {
        if model.showGeneral {
            general
        } else if let index = model.items.firstIndex(where: { $0.id == model.selection }) {
            let id = model.items[index].id
            VStack(alignment: .leading, spacing: 0) {
                Picker("", selection: $model.tab) {
                    Text(L("來源")).tag(SettingsModel.Tab.source)
                    Text(L("顯示")).tag(SettingsModel.Tab.display)
                    Text(L("滑鼠")).tag(SettingsModel.Tab.mouse)
                }
                .modifier(TabBar(width: 260))

                Group {
                    switch model.tab {
                    case .source: source(index: index, id: id)
                    case .display: display(id: id)
                    case .mouse: mouse(index: index, id: id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .onChange(of: model.items[index].url) { model.urlChanged(for: id) }
            // A view per window, so moving to another window is not taken for an edit.
            .id(id)
        } else {
            Text(L("按左下角的 + 新增一個視窗"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// One line saying how the addresses were understood, so a slip shows before saving.
    @ViewBuilder
    private func addressSummary(_ lines: [StreamPlan.Line]) -> some View {
        if !lines.isEmpty {
            let invalid = lines.filter { $0.kind == .invalid }.map { "\($0.number)" }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Self.describe(lines))
                    .foregroundStyle(.secondary)
                if !invalid.isEmpty {
                    Text(L("第 %@ 行看不懂", invalid.joined(separator: L("、"))))
                        .foregroundStyle(.red)
                }
            }
            .font(.callout)
            .lineLimit(2)
        }
    }

    /// A button showing a shortcut; clicked, it waits for the keys of a new one.
    @ViewBuilder
    private func shortcutRecorder(_ action: HotKeyAction) -> some View {
        let shortcut = model.shortcut(for: action)
        let recording = model.recording == action
        let failed = shortcut.map { model.failedShortcuts.contains($0) } ?? false
        HStack(spacing: 6) {
            if failed {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(L("這組按鍵被其他 app 或系統佔用了，換一組吧"))
                    .accessibilityLabel(L("這組按鍵被其他 app 或系統佔用了，換一組吧"))
            }
            Button {
                recording ? model.stopRecording() : model.startRecording(action)
            } label: {
                Text(recording ? L("按下快捷鍵…") : shortcut?.text ?? L("未設定"))
                    .kerning(recording || shortcut == nil ? 0 : 1.5)
                    .foregroundStyle(recording ? Color.accentColor : shortcut == nil ? .secondary : .primary)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 96)
            }
            .controlSize(.large)
            // Always there, unseen when there is nothing to clear, so the buttons line up.
            let clearable = shortcut != nil && !recording
            Button {
                model.setShortcut(nil, for: action)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("清除這個快捷鍵"))
            .accessibilityLabel(L("清除這個快捷鍵"))
            .accessibilityHidden(!clearable)
            .opacity(clearable ? 1 : 0)
            .disabled(!clearable)
        }
    }

    /// A small on-off button. Chosen ones are filled in, in a colour that stays when the window is not in front.
    /// `width` is the least it takes; longer words, as in English, widen it.
    private func chip(_ title: String, on: Bool, width: CGFloat, spoken: String? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 5)
                .frame(minWidth: width, minHeight: 22)
                .foregroundStyle(on ? Color.white : Color.secondary)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(on ? Color.blue : Color.gray.opacity(0.2))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken ?? title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A time of day, as minutes since midnight, for a time picker that wants a date.
    static func timeBinding(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                set((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
            }
        )
    }

    static func describe(_ lines: [StreamPlan.Line]) -> String {
        func one(_ kind: StreamPlan.Line.Kind) -> String {
            switch kind {
            case .camera(let qualities): qualities > 1 ? L("攝影機，%@ 種畫質", qualities) : L("攝影機")
            case .youtube: "YouTube"
            case .channel: L("YouTube 頻道")
            case .web: L("網頁")
            case .image: L("圖片")
            case .file: L("清單檔案")
            case .folder: L("圖片資料夾")
            case .invalid: ""
            }
        }
        if lines.count == 1 { return one(lines[0].kind) }
        var parts: [String] = []
        let cameras = lines.filter { if case .camera = $0.kind { return true } else { return false } }
        if !cameras.isEmpty {
            // Which lines carry several resolutions is the thing most easily got wrong.
            let several = cameras.compactMap { line -> String? in
                guard case .camera(let qualities) = line.kind, qualities > 1 else { return nil }
                return L("第 %@ 行 %@ 種畫質", line.number, qualities)
            }
            parts.append(L("攝影機 %@", cameras.count) + (several.isEmpty ? "" : L("（%@）", several.joined(separator: L("、")))))
        }
        for (kind, title) in [(StreamPlan.Line.Kind.youtube, "YouTube"), (.channel, L("YouTube 頻道")), (.web, L("網頁")), (.image, L("圖片"))] {
            let count = lines.filter { $0.kind == kind }.count
            if count > 0 { parts.append("\(title) \(count)") }
        }
        let valid = lines.filter { $0.kind != .invalid }.count
        return L("清單 %@ 筆", valid) + (parts.isEmpty ? "" : L("：##list") + parts.joined(separator: L("、")))
    }

    /// Help text: small and grey, a paragraph per line of `text`.
    private func caption(_ text: String) -> some View {
        let paragraphs = text.split(separator: "\n").map(String.init)
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                helpParagraph(paragraph)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Help text under a section, in line with the section's title and rows. What takes more
    /// than a line or two goes in `more`, behind a question mark.
    private func footnote(_ text: String, more: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            caption(text)
            if let more {
                HelpButton { caption(more) }
            }
        }
        .padding(.leading, 10)
    }

    /// A paragraph that opens with a short label and a colon gets the label in a stronger weight.
    private func helpParagraph(_ paragraph: String) -> Text {
        // English headings run longer than Chinese ones.
        if let colon = paragraph.range(of: L("：")),
           paragraph.distance(from: paragraph.startIndex, to: colon.lowerBound)
            <= (paragraph[..<colon.lowerBound].unicodeScalars.contains { $0.value >= 0x3000 } ? 8 : 24) {
            return Text(paragraph[..<colon.upperBound]).fontWeight(.semibold).foregroundStyle(.secondary)
                + Text(paragraph[colon.upperBound...]).foregroundStyle(.secondary)
        }
        return Text(paragraph).foregroundStyle(.secondary)
    }

    // MARK: - General

    private var general: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.generalTab) {
                Text(L("視窗")).tag(SettingsModel.GeneralTab.windows)
                Text(L("快捷鍵##tab")).tag(SettingsModel.GeneralTab.shortcuts)
                Text(L("連線##tab")).tag(SettingsModel.GeneralTab.connections)
                Text("App").tag(SettingsModel.GeneralTab.app)
            }
            .modifier(TabBar(width: 380))

            Form {
                switch model.generalTab {
                case .windows: windowOptions
                case .shortcuts: shortcutOptions
                case .connections: connectionOptions
                case .app: appOptions
                }
            }
            .formStyle(.grouped)
            // Each tab starts at its top.
            .id(model.generalTab)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// How windows behave, and their groups.
    @ViewBuilder
    private var windowOptions: some View {
        Section {
            Toggle(L("拖曳時貼齊格線"), isOn: model.generalBinding(\.snapEnabled))
            Toggle(L("看不到時自動暫停"), isOn: model.generalBinding(\.pauseWhenHidden))
            Toggle(L("同時只讓一個視窗有聲音"), isOn: model.generalBinding(\.oneSoundAtATime) { model.groupsChanged() })
            Toggle(L("播放、暫停和靜音時聲音淡入淡出"), isOn: model.generalBinding(\.fadeSound))
            Toggle(L("別的 app 全螢幕時，置頂視窗退到後面"), isOn: model.generalBinding(\.yieldToFullScreen) {
                model.fullScreenOptionChanged()
            })
        } header: {
            Text(L("視窗"))
        } footer: {
            footnote(L("看不到超過 3 秒的視窗會暫停，有聲音的除外。"), more: L("""
            視窗在別的桌面或被整個蓋住超過 3 秒就暫停，看得到時自動繼續。
            聲音開著的視窗不會被暫停。
            全螢幕的影片或 app 會蓋過同一個螢幕上的置頂視窗，結束後視窗回到最上層。
            同時只有一個視窗有聲音：最後播放或開聲音的那個。其他開著聲音的視窗暫時讓出，它停下來時就拿回聲音；你自己按的靜音不會被改動。群組裡的視窗改用群組的設定。
            """))
        }
        Section {
            ForEach(model.groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("", text: model.groupBinding(group.id, \.name), prompt: Text(L("群組名稱")))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .help(L("點一下改名稱"))
                            .accessibilityLabel(L("群組名稱"))
                        Button { model.removeGroup(group.id) } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(L("刪除群組，裡面的視窗不會被刪除"))
                        .accessibilityLabel(L("刪除群組「%@」", group.name.isEmpty ? L("未命名群組") : group.name))
                    }
                    HStack(spacing: 16) {
                        Toggle(L("只播放一個"), isOn: model.groupBinding(group.id, \.onePlaying))
                        Toggle(L("只有一個有聲音"), isOn: model.groupBinding(group.id, \.oneSound))
                        Spacer()
                        Text(L("%@ 個視窗", model.items.filter { model.groupID(of: $0.id) == group.id }.count))
                            .foregroundStyle(.secondary)
                    }
                    .toggleStyle(.checkbox)
                }
                .padding(.vertical, 2)
            }
            HStack {
                if model.groups.isEmpty {
                    Text(L("還沒有群組")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("新增群組")) { model.addGroup() }
            }
        } header: {
            Text(L("群組"))
        } footer: {
            footnote(L("在視窗的「顯示」頁選擇群組，或在側邊欄把視窗拖進群組。"), more: L("""
            在視窗的「顯示」頁選擇它的群組。每個群組各自計算，不同群組可以同時各有一個在播放、各有一個有聲音。
            只播放一個：播放群組裡的一個視窗時，其他的會暫停，要自己按播放才會再播。
            只有一個有聲音：和上面的規則一樣，但只在群組裡計算。
            """))
        }
    }

    /// The keys that work in any app.
    @ViewBuilder
    private var shortcutOptions: some View {
        Section {
            Toggle(L("使用快捷鍵"), isOn: model.generalBinding(\.hotKeysEnabled) { model.hotKeysChanged() })
            ForEach(HotKeyAction.allCases, id: \.self) { action in
                LabeledContent(action.title) {
                    shortcutRecorder(action)
                }
                .disabled(!model.hotKeysEnabled)
            }
            if let hint = model.recordingHint, model.recording != nil {
                Text(hint)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(L("恢復預設")) { model.resetShortcuts() }
                    .disabled(!model.hotKeysEnabled)
            }
        } footer: {
            footnote(L("""
            點快捷鍵後按下新的組合鍵；按 esc 取消，按 delete 清除。在任何 app 裡都能用。
            暫時隱藏的視窗不會記住，重新啟動 app 後會回來。
            """))
        }
    }

    /// What the app connects to.
    @ViewBuilder
    private var connectionOptions: some View {
        Section {
            TextField(L("主機"), text: $model.protectHost, prompt: Text("192.168.1.1"))
            SecureField(L("API 金鑰"), text: $model.protectKey, prompt: Text(L("在主控台建立")))
            LabeledContent(L("狀態")) {
                HStack(spacing: 10) {
                    Text(model.protectStatus)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                    if model.protectAccountChanged {
                        Button(L("儲存並連線")) { model.saveProtectAccount() }
                    } else if model.protectReady {
                        Button(L("重新連線")) { ProtectClient.shared.restart(); model.refreshProtectStatus() }
                    }
                }
            }
        } header: {
            Text("UniFi Protect")
        } footer: {
            footnote(L("在 UniFi 主控台的「設定 › Control Plane › Integrations」建立 API 金鑰。"), more: L("""
            在 UniFi 主控台的「設定 › Control Plane › Integrations」建立 API 金鑰。
            設定後，可以在視窗的「來源」頁直接挑攝影機，也能讓視窗在門鈴響、偵測到人或車時放大或閃框。
            金鑰和串流網址一樣，存在只有你能讀的檔案裡。
            """))
        }
        homeAssistant
        Section {
            LabeledContent("yt-dlp") {
                HStack(spacing: 10) {
                    Text(model.ytdlpStatus)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                    if !model.ytdlpInstalled {
                        Button(L("安裝")) { model.installOrUpdateYTDLP() }
                            .disabled(model.ytdlpBusy)
                    }
                }
            }
            .onAppear { model.refreshYTDLP() }
            // The daily update runs in the background, also while this page is open.
            .onReceive(NotificationCenter.default.publisher(for: YTDLP.didChange)) { _ in model.refreshYTDLP() }
            if model.ytdlpInstalled {
                LabeledContent(L("版本")) {
                    Text(model.ytdlpVersion ?? "—").foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent(L("上次檢查更新")) {
                    HStack(spacing: 10) {
                        Text(model.ytdlpChecked ?? L("還沒檢查過")).foregroundStyle(.secondary)
                        Button(L("立即更新")) { model.installOrUpdateYTDLP() }
                            .disabled(model.ytdlpBusy)
                    }
                }
            }
        } header: {
            Text("YouTube")
        } footer: {
            footnote(L("""
            有 yt-dlp 時，YouTube 用系統播放器播放，比內嵌播放器省資源，也才能列出頻道的直播。
            app 每天自動檢查更新。
            """))
        }
    }

    /// The app itself: its language, starting it, what it keeps, removing it.
    @ViewBuilder
    private var appOptions: some View {
        Section {
            Picker(L("語言"), selection: model.language) {
                ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                caption(L("選單和設定立刻換成新的語言，其他地方在重新啟動後更新。"))
                Spacer()
                if Bundle.main.bundlePath.hasSuffix(".app") {
                    Button(L("重新啟動")) { model.relaunch() }
                        // Restarting would drop changes to a window not yet saved.
                        .disabled(model.hasUnsavedChanges)
                        .help(model.hasUnsavedChanges ? L("有尚未儲存的修改，請先儲存再重新啟動") : "")
                }
            }
        }
        Section(L("啟動")) {
            if model.canLaunchAtLogin {
                Toggle(L("登入時啟動"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            } else {
                caption(L("從 app 啟動時才能設定登入時啟動。"))
            }
        }
        Section {
            LabeledContent(L("快取")) {
                HStack(spacing: 10) {
                    Text(model.cacheSize).foregroundStyle(.secondary)
                    Button(L("清除快取")) { model.clearCaches() }
                }
            }
        } header: {
            Text(L("儲存空間"))
        } footer: {
            footnote(L("快取是下載過的網路圖片、各視窗最後的畫面和網頁快取，清掉後需要時會重新下載。"))
        }
        .onAppear { model.measureCaches() }
        // On its own, away from the button that only clears the caches.
        Section {
            HStack {
                Spacer()
                Button(L("解除安裝 Porthole…"), role: .destructive) { model.uninstall() }
            }
        } footer: {
            footnote(L("解除安裝會刪除 Porthole 在這台 Mac 上存的所有東西，再把 app 移到垃圾桶。"))
        }
    }

    private var homeAssistant: some View {
        Section {
            Toggle(L("讓 Home Assistant 控制視窗"), isOn: Binding(
                get: { model.homeAssistantOn }, set: { model.homeAssistantOn = $0 }
            ))
            if model.homeAssistantOn {
                TextField(L("MQTT 主機"), text: $model.homeAssistantHost, prompt: Text("homeassistant.local"))
                TextField(L("使用者名稱"), text: $model.homeAssistantUser, prompt: Text("porthole"))
                SecureField(L("密碼"), text: $model.homeAssistantPassword)
                LabeledContent(L("狀態")) {
                    HStack(spacing: 10) {
                        Text(model.homeAssistantStatus)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                        if model.homeAssistantChanged {
                            Button(L("儲存並連線")) { model.saveHomeAssistant() }
                        }
                    }
                }
            }
        } header: {
            Text("Home Assistant")
        } footer: {
            footnote(L("需要 Home Assistant 的 MQTT 整合和 Mosquitto broker。"), more: L("""
            需要 Home Assistant 的 MQTT 整合和 Mosquitto broker。連上後會自動出現 Porthole 裝置，可以控制每個視窗的顯示、播放、音量和放大。
            只會送出視窗的名稱和狀態，不會送出串流網址。主機以 mqtts:// 開頭時連線會加密，否則沒有加密，請只在信任的網路使用。
            """))
        }
    }

    // MARK: - One window

    private func source(index: Int, id: UUID) -> some View {
        Form {
            Section {
                LabeledContent(L("名稱")) {
                    HStack(spacing: 10) {
                        TextField(L("名稱"), text: $model.items[index].name, prompt: Text(L("客廳")))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                        if model.canNameFromURL(id) {
                            Button(L("用標題命名")) { model.nameFromURL(for: id) }
                                .help(L("把名稱換成 YouTube 上的影片標題或頻道名稱；之後換網址時名稱會跟著更新"))
                        }
                    }
                }
            }
            let lines = StreamPlan.lines(in: model.items[index].url)
            Section {
                AddressEditor(
                    text: $model.items[index].url,
                    invalidLines: Set(lines.filter { $0.kind == .invalid }.map(\.number))
                )
                .frame(height: 110)
                addressSummary(lines)
                HStack(spacing: 8) {
                    Button(L("選擇清單檔案…")) { model.chooseListFile(for: id) }
                    Button(L("從 Protect 加入攝影機…")) { model.openProtectPicker(for: id) }
                        .disabled(!model.protectReady)
                        .help(model.protectReady ? L("列出 Protect 的攝影機，挑一台自動填好網址") : L("先在「一般 › 連線」填好 UniFi Protect 的主機和 API 金鑰"))
                }
            } header: {
                Text(L("網址"))
            } footer: {
                footnote(L("填攝影機、YouTube、網頁或圖片的網址，一行一個。名稱和網址要按「儲存並連線」才會生效。"), more: L("""
                攝影機：Protect 的 RTSPS 網址。rtsps://…:7441 會自動改用 rtsp://…:7447。同一台的高、中、低畫質網址寫在同一行、用空格隔開，會依視窗大小自動挑選。
                YouTube：影片、直播或頻道（youtube.com/@帳號）的網址。頻道會列出它所有的直播。
                網頁：任何 https:// 網址。
                圖片：以 .jpg、.png、.gif 等結尾的網址，或本機圖片的路徑（例如 ~/Pictures/地圖.png）。其他網址如果回傳的是圖片，也會當成圖片。填資料夾的路徑會輪播裡面的圖片。
                清單：一行一個網址，以上各種可以混用，網址後空一格可以寫名稱。太長的行不會折行，往右捲動來看。也可以填 .txt 或 .md 清單檔案的路徑。播完自動換下一個，雙擊視窗可以選台。
                """))
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding(
            get: { model.protectPickerFor == id },
            set: { if !$0 { model.protectPickerFor = nil } }
        )) {
            protectPicker
        }
    }

    private var protectPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("從 Protect 加入攝影機"))
                .font(.headline)
            List(model.protectCameras) { camera in
                HStack(spacing: 8) {
                    Image(systemName: "video")
                        .accessibilityHidden(true)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                    Text(camera.title)
                    if !camera.isConnected {
                        Text(L("離線"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("加入")) { model.pick(camera) }
                        .disabled(model.protectBusy)
                }
                .padding(.vertical, 2)
            }
            .frame(height: 240)
            if let note = model.protectPickerNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            caption(L("會填入這台攝影機的高、中、低畫質網址，依視窗大小自動挑選。還沒開的畫質會順便在 Protect 裡打開。"))
            HStack {
                Spacer()
                Button(L("取消")) { model.protectPickerFor = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    @ViewBuilder
    private func display(id: UUID) -> some View {
        if let config = model.configs[id] {
            Form {
                Section {
                    Toggle(L("顯示視窗"), isOn: model.binding(id, \.hidden, inverted: true))
                    Picker(L("群組"), selection: model.windowGroupBinding(id)) {
                        Text(L("無")).tag(UUID?.none)
                        ForEach(model.groups) { group in
                            Text(group.name.isEmpty ? L("未命名群組") : group.name).tag(UUID?.some(group.id))
                        }
                        Divider()
                        Text(L("新增群組…")).tag(UUID?.some(SettingsModel.newGroupTag))
                    }
                    if let group = model.groupID(of: id) {
                        // The group itself, edited here too, so a new one needs no trip to the General page.
                        VStack(alignment: .leading, spacing: 8) {
                            TextField(L("群組名稱"), text: model.groupBinding(group, \.name), prompt: Text(L("群組名稱")))
                                .textFieldStyle(.roundedBorder)
                            HStack(spacing: 16) {
                                Toggle(L("只播放一個"), isOn: model.groupBinding(group, \.onePlaying))
                                Toggle(L("只有一個有聲音"), isOn: model.groupBinding(group, \.oneSound))
                            }
                            .toggleStyle(.checkbox)
                            caption(L("群組的設定會套用到群組裡的每個視窗。"))
                        }
                        .padding(.leading, 12)
                    }
                    Picker(L("尺寸"), selection: model.binding(id, \.widgetSize)) {
                        ForEach(WidgetSize.allCases, id: \.self) { size in
                            let points = GridSpec().size(size)
                            Text(L("%@ × %@（%@ × %@ px）", size.columns, size.rows, Int(points.width), Int(points.height))).tag(size)
                        }
                    }
                    Picker(L("畫面"), selection: model.binding(id, \.fillMode)) {
                        ForEach(FillMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker(L("視窗層級"), selection: model.binding(id, \.level)) {
                        ForEach(WindowLevelMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Toggle(L("顯示在所有桌面"), isOn: model.binding(id, \.allDesktops))
                    Toggle(L("顯示串流資訊"), isOn: model.binding(id, \.showInfo))
                    Picker(L("攝影機畫質"), selection: model.binding(id, \.cameraDetail)) {
                        ForEach(CameraDetail.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .help(L("攝影機有多個畫質的網址時，挑哪一個：剛好蓋住視窗的、再高一級的，或最高的"))
                    if model.showsSlideshow(id) {
                        Picker(L("輪播間隔"), selection: model.binding(id, \.slideInterval)) {
                            ForEach(SlideInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .help(L("清單或資料夾裡有多張圖片時，每張顯示多久再換下一張。暫停時停在目前這張"))
                        Toggle(L("隨機順序"), isOn: model.binding(id, \.slideShuffle))
                    }
                    if model.showsWebImage(id) {
                        Picker(L("網路圖片更新"), selection: model.binding(id, \.imageUpdate)) {
                            ForEach(ImageRefresh.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .help(L("網路上的圖片多久重新下載一次。下載過的圖片會存在這台 Mac 上，重開 app 時直接顯示；按「重新連線」一定會重新下載。本機圖片檔案有變動時會自動重新讀取"))
                    }
                }
                Section(L("時段")) {
                    Toggle(L("只在指定時段顯示或播放"), isOn: Binding(
                        get: { config.schedule != nil },
                        set: { on in model.updateWindow(id) { $0.schedule = on ? ShowSchedule() : nil }; model.refreshConfigs() }
                    ))
                    if let schedule = config.schedule {
                        let set: (@escaping (inout ShowSchedule) -> Void) -> Void = { change in
                            model.updateWindow(id) { config in
                                guard var value = config.schedule else { return }
                                change(&value)
                                config.schedule = value
                            }
                            model.refreshConfigs()
                        }
                        LabeledContent(L("星期")) {
                            HStack(spacing: 4) {
                                // Monday first, as calendars here are laid out.
                                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                                    let on = schedule.days.contains(day)
                                    let toggle = { set { if on { $0.days.remove(day) } else { $0.days.insert(day) } } }
                                    chip(ShowSchedule.dayNames[day - 1], on: on, width: 26,
                                     spoken: Calendar.current.standaloneWeekdaySymbols[day - 1], action: toggle)
                                }
                            }
                        }
                        DatePicker(L("開始"), selection: Self.timeBinding(schedule.start) { minutes in set { $0.start = minutes } },
                                   displayedComponents: .hourAndMinute)
                        DatePicker(L("結束"), selection: Self.timeBinding(schedule.end) { minutes in set { $0.end = minutes } },
                                   displayedComponents: .hourAndMinute)
                        Picker(L("時段外"), selection: Binding(get: { schedule.mode }, set: { mode in set { $0.mode = mode } })) {
                            ForEach(ShowSchedule.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        caption(Self.scheduleExplanation(schedule))
                    }
                }
                Section(L("Protect 事件")) {
                    if !model.protectReady {
                        caption(L("先在「一般 › 連線」填好 UniFi Protect 的主機和 API 金鑰，攝影機偵測到東西時這個視窗就能放大或閃框。"))
                    } else {
                        Toggle(L("偵測到時提醒"), isOn: Binding(
                            get: { config.protectReaction != nil },
                            set: { on in model.updateWindow(id) { $0.protectReaction = on ? ProtectReaction() : nil }; model.refreshConfigs() }
                        ))
                        if let reaction = config.protectReaction {
                            let set: (@escaping (inout ProtectReaction) -> Void) -> Void = { change in
                                model.updateWindow(id) { config in
                                    guard var value = config.protectReaction else { return }
                                    change(&value)
                                    config.protectReaction = value
                                }
                                model.refreshConfigs()
                            }
                            LabeledContent(L("事件")) {
                                HStack(spacing: 4) {
                                    ForEach(ProtectEventKind.allCases, id: \.self) { kind in
                                        let on = reaction.kinds.contains(kind)
                                        chip(kind.title, on: on, width: 38) {
                                            set { if on { $0.kinds.remove(kind) } else { $0.kinds.insert(kind) } }
                                        }
                                    }
                                }
                            }
                            Picker(L("動作"), selection: Binding(get: { reaction.action }, set: { value in set { $0.action = value } })) {
                                ForEach(ProtectReaction.Action.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            if reaction.action == .flash {
                                LabeledContent(L("顏色")) {
                                    HStack(spacing: 8) {
                                        ForEach(ProtectReaction.FlashColor.allCases, id: \.self) { color in
                                            let on = reaction.color == color
                                            Button { set { $0.color = color } } label: {
                                                Circle()
                                                    .fill(Color(nsColor: color.nsColor))
                                                    .frame(width: 18, height: 18)
                                                    .overlay(Circle().strokeBorder(Color.primary.opacity(on ? 0.9 : 0), lineWidth: 2).padding(-4))
                                                    .padding(4)
                                                    .contentShape(Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .help(color.title)
                                            .accessibilityLabel(color.title)
                                            .accessibilityAddTraits(on ? .isSelected : [])
                                        }
                                    }
                                }
                            }
                            Picker(L("持續"), selection: Binding(get: { reaction.seconds }, set: { value in set { $0.seconds = value } })) {
                                ForEach(Set([10, 15, 30, 60, reaction.seconds]).sorted(), id: \.self) { Text(L("%@ 秒", $0)).tag($0) }
                            }
                            caption(model.protectMatch(for: id, reaction: reaction))
                        }
                    }
                }
                Section {
                    Toggle(L("靜音"), isOn: model.binding(id, \.muted))
                    HStack {
                        Image(systemName: VolumeIcon.name(volume: config.volume, muted: config.muted))
                            .accessibilityHidden(true)
                            .frame(width: 22)
                        Slider(value: model.binding(id, \.volume), in: 0.05...1)
                            .accessibilityLabel(L("音量"))
                            .disabled(config.muted)
                        Text("\(Int((config.volume * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                } header: {
                    Text(L("聲音（YouTube）"))
                } footer: {
                    footnote(L("這一頁的選項會立刻生效，和視窗右鍵選單裡的是同一組設定。"))
                }
            }
            .formStyle(.grouped)
        } else {
            Text(L("這個視窗還沒儲存。按「儲存並連線」之後就能設定顯示方式。"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    static func scheduleExplanation(_ schedule: ShowSchedule) -> String {
        let overnight = L("結束早於開始時，會跨過午夜到隔天。")
        switch schedule.mode {
        case .show:
            if schedule.days.isEmpty { return L("沒有選任何一天，視窗不會出現。") }
            return L("%@顯示，其他時間隱藏並停止播放。", schedule.summary) + overnight
        case .play:
            if schedule.days.isEmpty { return L("沒有選任何一天，視窗一直是暫停的。") }
            return L("%@播放。時段結束時，正在播的會暫停，時段開始再自動繼續；", schedule.summary)
                + L("原本就是你暫停的，維持暫停。時段外按播放也可以看。") + overnight
        }
    }

    private func mouse(index: Int, id: UUID) -> some View {
        Form {
            if model.configs[id] == nil {
                Section {
                    caption(L("這個視窗還沒儲存。按「儲存並連線」之後就能設定單擊、雙擊和長按。"))
                }
            } else {
                mouseActions(id: id)
            }
            openSettings(index: index)
        }
        .formStyle(.grouped)
    }

    private func mouseActions(id: UUID) -> some View {
        Section {
            mousePicker(.click, id: id, \.onClick)
            mousePicker(.doubleClick, id: id, \.onDoubleClick)
            mousePicker(.hold, id: id, \.onHold)
            // The window menu and Home Assistant enlarge too, whatever a hold does.
            Picker(L("放大尺寸"), selection: model.binding(id, \.holdZoom)) {
                ForEach(HoldZoom.sizes, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("放大時解除靜音"), isOn: model.binding(id, \.unmuteWhenLarge))
        } footer: {
            footnote(L("長按是按住約 0.3 秒不動。這幾項改了立刻生效。"), more: L("""
            單擊有設定動作、雙擊也有時，單擊要等一下（系統的雙擊間隔）才執行，確定不是雙擊。按住拖曳一樣是移動視窗。
            長按是按住約 0.3 秒不動。「暫時放大」和「按住時聽聲音」放開就恢復。
            這三項改了立刻生效。
            """))
        }
    }

    /// What "open" opens. Kept with the other unsaved edits, so it is there for new windows too.
    private func openSettings(index: Int) -> some View {
        Section {
            HStack(spacing: 8) {
                let action = model.items[index].doubleClick
                if let icon = action.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
                Text(action.appName ?? L("預設 app"))
                    .foregroundStyle(action.appPath == nil ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
                Button(L("選擇 app…")) { model.chooseApp(for: model.items[index].id) }
                Button(L("清除")) {
                    model.items[index].doubleClick.appPath = nil
                    model.items[index].doubleClick.profile = nil
                }
                .disabled(action.appPath == nil)
            }
            let found = model.browserProfiles(forAppAt: model.items[index].doubleClick.appPath)
            let profiles = found.profiles
            if let problem = found.problem {
                // macOS will not let the list be read: the user can hand the file over, or type the folder.
                LabeledContent("Profile") {
                    HStack(spacing: 10) {
                        TextField("Profile", text: Binding(
                            get: { model.items[index].doubleClick.profile ?? "" },
                            set: { model.items[index].doubleClick.profile = $0.isEmpty ? nil : $0 }
                        ), prompt: Text(L("或直接填：Default、Profile 1…")))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                        Button(L("讀取 profile 清單…")) { model.readBrowserProfiles(for: model.items[index].id) }
                    }
                }
                caption(L("""
                %@
                讀取清單：按「讀取 profile 清單…」，在跳出的視窗選「Local State」檔案。只授權這一個檔案、這一次，清單會記下來。
                自己填：填 profile 的資料夾名稱。在瀏覽器開 chrome://version，「設定檔路徑」的最後一段就是。
                """, problem))
            }
            if !profiles.isEmpty {
                Picker("Profile", selection: $model.items[index].doubleClick.profile) {
                    Text(L("不指定（用上次的）")).tag(String?.none)
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(String?.some(profile.directory))
                    }
                }
                if found.remembered {
                    HStack {
                        Spacer()
                        Button(L("重新讀取 profile 清單…")) { model.readBrowserProfiles(for: model.items[index].id) }
                            .help(L("清單是上次讀取時記下來的。在瀏覽器新增或改名 profile 之後，按這裡更新"))
                    }
                }
            }
            TextField(L("網址或參數"), text: $model.items[index].doubleClick.argument,
                      prompt: Text("https://192.168.0.1/protect/dashboard"))
            Toggle(L("執行前先確認"), isOn: Binding(
                get: { model.items[index].doubleClick.confirm ?? false },
                set: { model.items[index].doubleClick.confirm = $0 ? true : nil }
            ))
        } header: {
            Text(L("「開啟 app、網址或檔案」開啟的項目"))
        } footer: {
            footnote(L("按「儲存並連線」才會生效。"), more: L("""
            網址或檔案路徑：用選擇的 app 開啟，沒選 app 就用系統預設的。
            其他文字：當成啟動參數傳給選擇的 app。
            都留空：頻道和清單視窗開選台視窗，YouTube 視窗開影片頁面，其他視窗沒有作用。
            開啟的項目要按「儲存並連線」才會生效。
            """))
        }
    }

    private func mousePicker(_ gesture: MouseGesture, id: UUID, _ keyPath: WritableKeyPath<WindowConfig, MouseAction>) -> some View {
        Picker(gesture.title, selection: model.binding(id, keyPath)) {
            ForEach(MouseAction.choices(for: gesture), id: \.self) { Text($0.title).tag($0) }
        }
    }

}
