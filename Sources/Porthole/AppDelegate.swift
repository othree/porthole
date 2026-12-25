import AppKit
import StreamSource
import GridSnap
import ServiceManagement
import SwiftUI

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    /// Whether the item can be chosen. Menus that enable their items by themselves ask
    /// `validateMenuItem`, so `isEnabled` alone would be switched back on.
    var allowed = true {
        didSet { isEnabled = allowed }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { allowed }

    init(_ title: String, checked: Bool = false, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run() {
        handler()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = SettingsStore.shared
    private var lastSoundLog = ""
    private var statusDropTarget: StatusDropTarget?
    private var statusItem: NSStatusItem!
    /// The total of all streams, measured every few seconds and shown at the top of the menu bar menu.
    private var trafficItem: NSMenuItem?
    private var dailyItem: NSMenuItem?
    private var resourceItem: NSMenuItem?
    /// The window rows of the open menu bar menu, whose symbols are kept moving and current.
    private var windowItems: [UUID: NSMenuItem] = [:]
    private var badgeTimer: Timer?
    private var trafficTimer: Timer?
    private var badgeFrame = 0
    /// Nil until measured, so the placeholder is in the language the app has when it shows.
    private var measuredResources: String?
    private var resourceTitle: String { measuredResources ?? L("CPU：測量中…") }
    private let resources = ResourceUsage()
    private var trafficCounters: [UUID: Int64] = [:]
    private var quitSignals: [DispatchSourceSignal] = []
    private var quitting = false
    /// The last run, if it ended without quitting. Shown in the menu until looked at.
    private var lastRunProblem: RunRecord.Problem?

    /// Keeps the picture each window is showing, to have something to show the next time
    /// the app starts, while the streams are being connected to again.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        // Each window's picture is taken first; the system player may need a frame or two.
        let group = DispatchGroup()
        for player in players.values where !player.userPaused && !player.config.hidden {
            group.enter()
            player.savePoster { _ in group.leave() }
        }
        var answered = false
        let answer = {
            guard !answered else { return }
            answered = true
            self.settings.flushPendingSave()
            Poster.finishWriting()
            log(L("結束，留下各視窗最後的畫面"))
            RunRecord.end()
            LogFile.flush()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        group.notify(queue: .main, execute: answer)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: answer)
        return .terminateLater
    }

    /// Stops every window and connection, before the app's files are taken away.
    func prepareForUninstall() {
        settingsWindow?.close()
        ProtectClient.shared.stop()
        for player in players.values { player.close() }
        players = [:]
    }

    /// Draws the settings window again, after the app's language changed.
    private func redrawSettings() {
        guard let window = settingsWindow, let model = settingsModel else { return }
        DispatchQueue.main.async {
            window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
            window.title = model.title
        }
    }

    /// Quits, and opens the app again once this copy has gone.
    private func relaunch() {
        let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, Bundle.main.bundlePath]
        try? process.run()
        quit(nil)
    }

    /// Quits, closing any sheet first: AppKit will not quit while a window has one open.
    @objc func quit(_ sender: Any?) {
        settingsModel?.protectPickerFor = nil
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        // Not from a block on the main queue: quitting waits for the windows' pictures, which
        // arrive on the main queue, and it could not get to them while a block of it is running.
        RunLoop.main.perform { NSApp.terminate(sender) }
    }

    private var trafficSampled = ProcessInfo.processInfo.systemUptime
    private var internetTraffic = Traffic()
    private var localTraffic = Traffic()
    /// One controller per configured window.
    private var players: [UUID: PlayerWindowController] = [:]
    private let fullScreen = FullScreenWatch()
    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?
    private let mediaKeys = MediaKeys()
    private lazy var debugWindow = DebugWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("開發版")
        log(L("Porthole %@ 啟動，%@ 個視窗", version, settings.windows.count))
        lastRunProblem = RunRecord.begin()
        if let problem = lastRunProblem {
            log("⚠︎ \(problem.summary)" + (problem.report.map { L("。當機報告：%@", $0.lastPathComponent) } ?? ""))
        }
        NSApp.mainMenu = makeMainMenu()
        Installer.restoreLoginItem()
        // Once the windows are up, offer to move the app to the Applications folder.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { _ = Installer.offerIfNeeded() }
        // Someone opened the app again while it was running: show that it is here.
        DistributedNotificationCenter.default().addObserver(
            forName: SingleInstance.activateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            log(L("已經在執行中，改為顯示設定視窗"))
            self?.openSettings()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = trayIcon()
        // No tooltip: the icon changes while streams load, and AppKit can then leave the
        // tooltip stuck on screen, away from the menu bar.
        statusItem.button?.setAccessibilityLabel("Porthole")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        // Links and files dropped on the icon become a new window.
        statusDropTarget = StatusDropTarget { [weak self] urls in self?.addWindow(dropped: urls) ?? false }
        if let window = statusItem.button?.window {
            window.registerForDraggedTypes([.fileURL, .URL, .string])
            window.delegate = statusDropTarget
        }

        // Posters are only for paused windows; anything else in the folder is a leftover.
        // Every window may have one: paused windows show theirs until played, the others
        // show the picture they had when the app quit while they connect.
        // A hidden window's would be out of date by the time it is shown.
        Poster.removeAll(except: Set(settings.windows.filter { !$0.hidden }.map(\.id)))
        // Being told to quit from outside (an update, a logout, `kill`) is an ordinary quit,
        // so that what must be done on the way out is done.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                // Not from inside this handler: quitting waits on the main queue for the
                // windows' pictures, and this handler is running on it.
                RunLoop.main.perform { [weak self] in self?.quit(nil) }
            }
            source.resume()
            quitSignals.append(source)
        }
        pruneStreamTitles()
        // One window is heard at a time; the others yield their sound until it stops.
        // Set before the windows are made, so their first moments follow the rules too.
        SoundFocus.shared.windows = { [weak self] in
            guard let self else { return [] }
            return self.settings.windows.compactMap { self.players[$0.id] }
        }
        SoundFocus.shared.enabled = { [weak self] in self?.settings.oneSoundAtATime ?? true }
        SoundFocus.shared.groups = { [weak self] in self?.settings.groups ?? [] }
        syncWindows()
        YTDLP.shared.updateIfDue()
        NetworkWatch.shared.start()
        DispatchQueue.global(qos: .background).async {
            ImageCache.clean()
            PrivateFile.tighten(AppFolder.url.appendingPathComponent("posters"))
        }
        // Protect: events from the console reach the windows that show those cameras.
        NotificationCenter.default.addObserver(forName: ProtectClient.eventArrived, object: nil, queue: .main) { [weak self] note in
            guard let event = note.object as? ProtectEvent else { return }
            self?.players.values.forEach { $0.react(to: event) }
        }
        NotificationCenter.default.addObserver(forName: NetworkWatch.cameBack, object: nil, queue: .main) { _ in
            ProtectClient.shared.networkCameBack()
            HomeAssistantLink.shared.reconnect()
        }
        NotificationCenter.default.addObserver(forName: NetworkWatch.changed, object: nil, queue: .main) { _ in
            ProtectClient.shared.networkChanged()
            HomeAssistantLink.shared.reconnect()
        }
        ProtectClient.shared.restart()
        // Home Assistant: told what the windows are doing, and may ask things of them.
        HomeAssistantLink.shared.windows = { [weak self] in self?.homeAssistantWindows ?? [] }
        HomeAssistantLink.shared.perform = { [weak self] in self?.run($0) }
        HomeAssistantLink.shared.start()
        // The console and the broker gave up on their connections while the Mac slept.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            ProtectClient.shared.didWake()
            HomeAssistantLink.shared.reconnect()
        }
        // Play/pause, next and previous keys go to the window playing with sound on.
        mediaKeys.windows = { [weak self] in self.map { Array($0.players.values) } ?? [] }
        let soundTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            // What no other change caught, such as a window put away, is caught here.
            SoundFocus.shared.refresh()
            // --sound-log writes who is heard whenever it changes, for testing.
            if TestHooks.flag("--sound-log"), let self {
                let state = self.settings.windows.compactMap { self.players[$0.id] }.map { player in
                    let sound = player.isMuted ? "muted" : player.hasYieldedSound ? "yielded" : SoundFocus.shared.heard(beside: player) == player.id ? "HEARD" : "on"
                    // What the system player really does, not only what it was told.
                    let real = player.player.map { $0.isMuted ? "/silent" : String(format: "/%.2f", $0.volume) } ?? ""
                    return "\(player.config.name)=\(player.userPaused ? "paused" : "playing")/\(sound)\(real)"
                }.joined(separator: " ")
                if state != self.lastSoundLog { log("(test) " + state); self.lastSoundLog = state }
            }
            self?.mediaKeys.update()
            HomeAssistantLink.shared.update()
        }
        soundTimer.tolerance = 0.25
        applyHotKeys()
        fullScreen.isNeeded = { [weak self] in
            self?.players.values.contains { $0.config.level == .floating && $0.panel.isVisible } ?? false
        }
        fullScreen.onChange = { [weak self] covered in
            self?.players.values.forEach { player in
                player.setSteppedAside(player.panel.screen.map { covered.contains($0.frame) } ?? false)
            }
        }
        applyFullScreenOption()
        // Windows come and go with their schedules. Checked often, so a change shows within the minute.
        let scheduleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.applySchedules() }
        scheduleTimer.tolerance = 3
        // PORTHOLE_EDIT="seconds:+address seconds:=address" adds a line to the first window's address, or
        // replaces it, and saves, as the settings window would, for testing.
        for part in (TestHooks.value("PORTHOLE_EDIT") ?? "").split(separator: " ") {
            guard let colon = part.firstIndex(of: ":"), let seconds = Double(part[..<colon]) else { continue }
            let edit = part[part.index(after: colon)...]
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
                openSettings()
                guard let model = settingsModel, !model.items.isEmpty else { return }
                let address = String(edit.dropFirst())
                model.items[0].url = edit.hasPrefix("+") ? model.items[0].url + "\n" + address : address
                model.save()
            }
        }
        // PORTHOLE_OPEN="seconds:address seconds:address" runs porthole:// commands, as `open` would, for testing.
        for part in (TestHooks.value("PORTHOLE_OPEN") ?? "").split(separator: " ") {
            guard let colon = part.firstIndex(of: ":"), let seconds = Double(part[..<colon]),
                  let url = URL(string: String(part[part.index(after: colon)...])) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.run(url) }
        }
        // PORTHOLE_DROP="seconds:menu|settings:path,path" drops files or addresses as a drag would, for testing.
        if let drop = TestHooks.value("PORTHOLE_DROP") {
            let parts = drop.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, let seconds = Double(parts[0]) {
                let urls = parts[2].split(separator: ",").map { item -> URL in
                    let text = String(item)
                    return text.contains("://") ? URL(string: text)! : URL(fileURLWithPath: text)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                    if parts[1] == "settings" {
                        self?.settingsModel?.addDropped(urls)
                    } else {
                        // Through a pasteboard, as a real drag would bring them.
                        let board = NSPasteboard(name: NSPasteboard.Name("porthole-test-drop"))
                        board.clearContents()
                        board.writeObjects(urls as [NSURL])
                        self?.addWindow(dropped: Dropped.urls(on: board))
                    }
                }
            }
        }
        // PORTHOLE_MENU=seconds opens the menu bar menu then, for 6 seconds, for screenshots;
        // seconds:window opens the first window's own menu.
        if let parts = TestHooks.value("PORTHOLE_MENU")?.split(separator: ":"), let seconds = parts.first.flatMap({ Double($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self else { return }
                let player = self.settings.windows.first.flatMap { self.players[$0.id] }
                guard let menu = parts.count > 1 ? player?.makeMenu?() : self.statusItem.menu else { return }
                let close = Timer(timeInterval: 6, repeats: false) { _ in menu.cancelTracking() }
                RunLoop.main.add(close, forMode: .common)
                if parts.count > 1 {
                    menu.popUp(positioning: nil, at: .zero, in: player?.videoView)
                } else {
                    self.statusItem.button?.performClick(nil)
                }
            }
        }
        // PORTHOLE_UNINSTALL=seconds uninstalls without asking, for testing; PORTHOLE_CLEAR_CACHES=seconds clears the caches.
        if let seconds = TestHooks.value("PORTHOLE_UNINSTALL").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                Uninstaller.confirmAndUninstall { self?.prepareForUninstall() }
            }
        }
        if let seconds = TestHooks.value("PORTHOLE_CLEAR_CACHES").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                Uninstaller.clearCaches { log("（測試）清除快取：\(Uninstaller.text($0))") }
            }
        }
        // PORTHOLE_MOUSE="seconds:click seconds:double seconds:hold" presses the first window's mouse, for testing.
        for part in (TestHooks.value("PORTHOLE_MOUSE") ?? "").split(separator: " ") {
            let bits = part.split(separator: ":")
            guard bits.count == 2, let seconds = Double(bits[0]) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let player = self?.settings.windows.first.flatMap({ self?.players[$0.id] }) else { return }
                switch bits[1] {
                case "enlarge":
                    player.zoom(to: player.commandZoom, for: nil)
                case "speaker":
                    player.toggleMute()
                case "pause":
                    player.togglePause()
                case "pick":
                    if let key = player.currentKey { player.select(key) }
                case "fill":
                    self?.updateWindow(player.id) { $0.fillMode = $0.fillMode == .fill ? .fit : .fill }
                case "quiet", "loud":
                    player.setVolume(bits[1] == "loud" ? 0.04 : 0)
                case "click":
                    player.dragBegan(); if !player.dragEnded() { player.clicked(count: 1) }
                case "double":
                    player.dragBegan(); if !player.dragEnded() { player.clicked(count: 1) }
                    player.dragBegan(); if !player.dragEnded() { player.clicked(count: 2) }
                case "hold":
                    player.dragBegan()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        log(L("（測試）放開長按，放開前視窗 %@×%@，聽聲音中：%@", Int(player.panel.frame.width), Int(player.panel.frame.height), player.listening))
                        if !player.dragEnded() { player.clicked(count: 1) }
                    }
                default: break
                }
            }
        }
        // Windows that fell back on the embedded player try the system player again now and then.
        let fallbackTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.players.values.forEach { $0.retryNativeIfLongOnFallback() }
        }
        fallbackTimer.tolerance = 10
        // Keep yt-dlp current while the app stays open for days.
        let updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in YTDLP.shared.updateIfDue() }
        updateTimer.tolerance = 600
        if !settings.windows.isEmpty, settings.windows.allSatisfy({ settings.url(for: $0.id).isEmpty }) {
            openSettings()
        }
        // `Porthole --install-yt-dlp` does what the menu item does, for use from a terminal.
        if TestHooks.flag("--install-yt-dlp") {
            YTDLP.shared.install { _ in }
        }
        // `Porthole --traffic` writes the figure to the log, for testing without opening the menu.
        if TestHooks.flag("--traffic") {
            let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.sampleTraffic() }
            timer.tolerance = 0.5
            let logTimer = Timer.scheduledTimer(withTimeInterval: 9, repeats: true) { [weak self] _ in
                guard let self else { return }
                log(self.internetTraffic.title(L("外網")))
                log(self.localTraffic.title(L("內網")))
                log(self.resourceTitle)
            }
            logTimer.tolerance = 1
        }
        // `Porthole --pause-test` pauses every window after a while and plays again later, for testing.
        if TestHooks.flag("--pause-test") {
            let delays = TestHooks.value("PORTHOLE_PAUSE_AT")?
                .split(separator: ",").compactMap { Double($0) } ?? [20, 40]
            for delay in delays {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                    players.values.forEach { $0.togglePause() }
                }
            }
        }
        // PORTHOLE_HOLD=from,to presses and holds every window between those seconds, for testing.
        if let times = TestHooks.value("PORTHOLE_HOLD")?.split(separator: ",").compactMap({ Double($0) }), times.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + times[0]) { [self] in
                players.values.forEach { $0.dragBegan() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + times[1]) { [self] in
                players.values.forEach { $0.dragEnded() }
            }
        }
        // PORTHOLE_CRASH_AT=seconds crashes the app on purpose, to test what the next launch says.
        if let seconds = TestHooks.value("PORTHOLE_CRASH_AT").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                log(L("故意當掉（測試）"))
                LogFile.flush()
                fatalError("PORTHOLE_CRASH_AT")
            }
        }
        // PORTHOLE_DARK=from,to acts as if the screen were locked between those seconds, for testing.
        if let times = TestHooks.value("PORTHOLE_DARK")?.split(separator: ",").compactMap({ Double($0) }), times.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + times[0]) { [self] in
                players.values.forEach { $0.screenWentDark(Notification(name: PlayerWindowController.screenLocked)) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + times[1]) { [self] in
                players.values.forEach { $0.screenCameBack(Notification(name: PlayerWindowController.screenUnlocked)) }
            }
        }
        // `Porthole --settings` opens the settings window, on the page named by PORTHOLE_SETTINGS_PAGE, for screenshots.
        if TestHooks.flag("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
                let page = TestHooks.value("PORTHOLE_SETTINGS_PAGE") ?? "general"
                openSettings(selecting: page == "general" ? nil : settings.windows.first?.id)
                let general = SettingsModel.GeneralTab(rawValue: page)
                settingsModel?.showGeneral = general != nil
                if let general { settingsModel?.generalTab = general }
                settingsModel?.tab = page == "display" ? .display : page == "mouse" ? .mouse : .source
                if let action = TestHooks.value("PORTHOLE_RECORD").flatMap(HotKeyAction.init) {
                    settingsModel?.startRecording(action)
                }
                // PORTHOLE_PICK=open opens the Protect camera picker for the first window; a camera id also picks it.
                if let pick = TestHooks.value("PORTHOLE_PICK"), let model = settingsModel, let first = settings.windows.first?.id {
                    model.openProtectPicker(for: first)
                    if pick != "open" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            if let camera = model.protectCameras.first(where: { $0.id == pick }) { model.pick(camera) }
                        }
                    }
                }
            }
            // PORTHOLE_SNAPSHOT=path draws the settings window into a picture, which works with the screen off.
            if let path = TestHooks.value("PORTHOLE_SNAPSHOT") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in
                    guard let view = settingsWindow?.contentView,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    log(L("設定視窗的圖存到 %@", path))
                }
            }
        }
        // PORTHOLE_WINDOW_SNAPSHOT=folder:seconds,seconds draws each window into a picture then, which works with the screen off.
        if let value = TestHooks.value("PORTHOLE_WINDOW_SNAPSHOT"), let colon = value.lastIndex(of: ":") {
            let folder = String(value[..<colon])
            for seconds in value[value.index(after: colon)...].split(separator: ",").compactMap({ Double($0) }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
                    for (index, player) in settings.windows.compactMap({ players[$0.id] }).enumerated() {
                        guard let view = player.panel.contentView,
                              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                        view.cacheDisplay(in: view.bounds, to: rep)
                        let path = "\(folder)/window\(index + 1)-\(Int(seconds)).png"
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                    log(L("視窗的圖存到 %@（%@ 秒）", folder, Int(seconds)))
                }
            }
        }
        // `Porthole --picker` opens every window's stream picker after a moment, for screenshots.
        if TestHooks.flag("--picker") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [self] in
                for player in players.values where player.hasChoices {
                    player.showPicker()
                }
            }
        }
        // `Porthole --debug` opens the debug window right away.
        if TestHooks.argument("--debug") {
            openDebugWindow()
        }
    }

    /// The menu bar icon: `TrayIcon` from the app bundle when there is one, otherwise a system symbol.
    private func trayIcon() -> NSImage? {
        let image = Bundle.main.image(forResource: "TrayIcon")
            ?? NSImage(systemSymbolName: "video.circle", accessibilityDescription: "Porthole")
        image?.size = NSSize(width: 18, height: 18)
        // A template image is drawn in the menu bar's own colour, light or dark.
        image?.isTemplate = true
        return image
    }

    // MARK: - Windows

    /// Makes the open windows match the settings: opens new ones, closes removed ones.
    private func syncWindows() {
        defer { SoundFocus.shared.refresh() }
        let wanted = Set(settings.windows.map(\.id))
        for (id, player) in players where !wanted.contains(id) {
            player.close()
            players[id] = nil
        }
        for window in settings.windows where players[window.id] == nil {
            let id = window.id
            let player = PlayerWindowController(id: id, settings: settings)
            player.otherFrames = { [weak self] in
                self?.players.values.filter { $0.id != id }.map(\.frame) ?? []
            }
            player.makeMenu = { [weak self] in
                let menu = NSMenu()
                self?.populate(menu, for: id)
                return menu
            }
            player.restorePosition()
            // Only now is it known which screen, and so how many pixels, the window has.
            player.updatePreferredResolution()
            players[id] = player
            // Put away before it is ever shown, for what puts the other windows away.
            if let schedule = window.schedule, schedule.hides(at: Date()) {
                player.concealments.insert(.schedule)
                if !window.hidden { log(L("[%@] %@（%@）", window.name, Concealment.schedule.text, schedule.summary)) }
            }
            if allConcealed { player.concealments.insert(.all) }
            if camerasConcealed, player.showsCamera { player.concealments.insert(.cameras) }
            if !window.hidden {
                player.show()
            }
        }
    }

    /// A new window, saved and shown at once, for links or files dropped on the menu bar icon.
    @discardableResult
    func addWindow(dropped urls: [URL]) -> Bool {
        let result = Dropped.newWindow(urls)
        if !result.refused.isEmpty {
            log(L("拖放的這些無法顯示：%@", result.refused.joined(separator: L("、"))))
        }
        guard !result.text.isEmpty else {
            NSSound.beep()
            return false
        }
        let window = WindowConfig(id: UUID(), name: result.name ?? settings.unusedName())
        settings.add(window)
        settings.setURL(result.text, for: window.id)
        log(L("從選單列圖示新增視窗「%@」", window.name))
        syncWindows()
        settingsModel?.adopt(window.id)
        return true
    }

    private func remove(_ id: UUID) {
        guard let window = settings.window(id) else { return }
        let alert = NSAlert()
        alert.messageText = L("移除「%@」？", window.name)
        alert.informativeText = L("這個視窗和它的網址會被刪除。")
        alert.addButton(withTitle: L("移除"))
        alert.addButton(withTitle: L("取消"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        log(L("移除視窗「%@」", window.name))
        settings.remove(id)
        syncWindows()
        settingsModel?.reload()
    }

    // MARK: - Menus

    /// Forgets the titles looked up for list entries that no window lists any more, so the
    /// store does not grow with every address ever tried.
    private func pruneStreamTitles() {
        let titles = Preferences.streamTitles
        guard !titles.isEmpty else { return }
        var listed = Set<String>()
        for window in settings.windows {
            switch StreamPlan.parse(settings.url(for: window.id)) {
            case .list(let entries):
                listed.formUnion(entries.map(\.text))
            case .file(let file):
                // A file that cannot be read now may be back later: leave everything as it is.
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
                listed.formUnion(StreamPlan.entries(inFile: text).map(\.text))
            case .single, .channel:
                break
            }
        }
        let kept = titles.filter { listed.contains($0.key) }
        if kept.count != titles.count {
            Preferences.streamTitles = kept
            log(L("清掉 %@ 個用不到的串流標題", titles.count - kept.count))
        }
    }

    /// Explains how the last run ended, and offers what is known: the crash report, the log.
    private func showLastRunProblem(_ problem: RunRecord.Problem) {
        lastRunProblem = nil
        let alert = NSAlert()
        alert.messageText = L("Porthole 上次沒有正常結束")
        alert.informativeText = problem.summary + L("。") + (problem.report == nil
            ? L("沒有找到 macOS 的當機報告。結束前的記錄留在記錄檔裡。")
            : L("macOS 留下了當機報告，結束前的記錄也留在記錄檔裡。回報問題時附上這兩個檔案會很有幫助。"))
        if problem.report != nil { alert.addButton(withTitle: L("顯示當機報告")) }
        alert.addButton(withTitle: L("顯示記錄檔"))
        alert.addButton(withTitle: L("關閉"))
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        LogFile.flush()
        switch (problem.report, answer) {
        case (let report?, .alertFirstButtonReturn):
            NSWorkspace.shared.activateFileViewerSelecting([report])
        case (nil, .alertFirstButtonReturn), (.some, .alertSecondButtonReturn):
            NSWorkspace.shared.activateFileViewerSelecting([LogFile.current])
        default:
            break
        }
    }

    // MARK: - Window states in the menu

    /// Sets the symbol in front of a window's name. A playing window gets a waveform whose
    /// bars light up in turn, so "playing" reads as movement rather than as one more static mark.
    private func updateBadge(of item: NSMenuItem, for id: UUID) {
        let badge = players[id]?.statusBadge ?? ("eye.slash", L("已隱藏"))
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        if badge.0 == "play.fill" {
            let steps = 4
            // With Reduce Motion on, the waveform stands still, fully lit.
            let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let level = still ? 1 : Double(badgeFrame % (steps + 1)) / Double(steps)
            item.image = NSImage(systemSymbolName: "waveform", variableValue: level, accessibilityDescription: badge.1)?
                .withSymbolConfiguration(configuration)
        } else {
            item.image = NSImage(systemSymbolName: badge.0, accessibilityDescription: badge.1)?
                .withSymbolConfiguration(configuration)
        }
        item.toolTip = badge.1
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusItem.menu, badgeTimer == nil else { return }
        // In the common modes, or it would stand still while the menu is open.
        // With Reduce Motion on nothing moves, and the timer only keeps the states current.
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let timer = Timer(timeInterval: still ? 1 : 0.3, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.badgeFrame += 1
            // Also keeps the states current while the menu stays open.
            for (id, item) in self.windowItems {
                self.updateBadge(of: item, for: id)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        badgeTimer = timer
        // Only sample traffic and resource usage while the menu is actually open.
        let traffic = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.sampleTraffic() }
        traffic.tolerance = 0.5
        RunLoop.main.add(traffic, forMode: .common)
        trafficTimer = traffic
        // Bring the figures up to date, graphics included, now that they are on screen. Twice:
        // a reading taken a moment ago makes the first one a no-op, and the app's own
        // graphics share needs two readings to be a rate.
        sampleTraffic()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.badgeTimer != nil else { return }
            self.sampleTraffic()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        badgeTimer?.invalidate()
        badgeTimer = nil
        trafficTimer?.invalidate()
        trafficTimer = nil
        windowItems = [:]
    }

    // The status item menu is rebuilt each time so the check marks are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        populate(menu, for: nil)
    }

    /// Fills the menu. With a window id (right-click on that window) its commands come
    /// first; in the menu bar every window gets a submenu.
    // MARK: - Traffic

    /// The streams of one kind, local or internet, added up.
    private struct Traffic {
        var mbps = 0.0
        var streams = 0

        func title(_ label: String) -> String {
            guard streams > 0 else { return L("%@：無", label) }
            // Megabits per second → gigabytes per day: × 86 400 s ÷ 8 bits ÷ 1000.
            let gigabytes = mbps * 10.8
            let amount = gigabytes >= 1000
                ? String(format: "%.2f TB", gigabytes / 1000)
                : gigabytes >= 10 ? String(format: "%.0f GB", gigabytes) : String(format: "%.1f GB", gigabytes)
            return String(format: LFormat("%@：%.2f Mbps · 每天約 %@"), label, mbps, amount)
        }
    }

    /// Adds up the bitrate of every window: measured for cameras, as declared by the stream for YouTube.
    /// Streams from the local network and from the internet are counted apart, since only the latter
    /// use the internet connection.
    private func sampleTraffic() {
        // A clock that setting the system time does not move.
        let now = ProcessInfo.processInfo.systemUptime
        let seconds = now - trafficSampled
        guard seconds > 0.5 else { return }
        var internet = Traffic()
        var local = Traffic()
        var counters: [UUID: Int64] = [:]
        for (id, player) in players {
            var rate: Double?
            if let mbps = player.playerMbps {
                rate = mbps
            } else if let count = player.cameraBytesReceived {
                counters[id] = count
                // A counter below its last reading belongs to a stream that was restarted.
                let previous = trafficCounters[id] ?? count
                rate = Double(count >= previous ? count - previous : 0) * 8 / seconds / 1_000_000
            }
            guard let rate else { continue }
            if player.isLocalNetwork {
                local.mbps += rate
                local.streams += 1
            } else {
                internet.mbps += rate
                internet.streams += 1
            }
        }
        trafficCounters = counters
        trafficSampled = now
        internetTraffic = internet
        localTraffic = local
        trafficItem?.title = internet.title(L("外網"))
        dailyItem?.title = local.title(L("內網"))
        // The graphics figures are only read while the menu that shows them is open.
        let watching = badgeTimer != nil || TestHooks.flag("--traffic")
        if let reading = resources.sample(includeGPU: watching) {
            let gpu = reading.gpu.map { String(format: " · GPU %.1f%%", $0) } ?? ""
            measuredResources = String(
                format: LFormat("CPU %.1f%%%@ · 記憶體 %.0f MB"),
                reading.cpu, gpu, Double(reading.memoryBytes) / 1_048_576
            )
            resourceItem?.title = resourceTitle
        }
    }

    private func populate(_ menu: NSMenu, for id: UUID?) {
        if id == nil {
            let item = NSMenuItem(title: internetTraffic.title(L("外網")), action: nil, keyEquivalent: "")
            item.isEnabled = false
            trafficItem = item
            menu.addItem(item)
            let daily = NSMenuItem(title: localTraffic.title(L("內網")), action: nil, keyEquivalent: "")
            daily.isEnabled = false
            dailyItem = daily
            menu.addItem(daily)
            let resource = NSMenuItem(title: resourceTitle, action: nil, keyEquivalent: "")
            resource.isEnabled = false
            resourceItem = resource
            menu.addItem(resource)
            menu.addItem(.separator())
        }
        if let id, let window = settings.window(id) {
            let title = NSMenuItem(title: window.name, action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            addWindowItems(to: menu, for: window, checked: allConcealed || camerasConcealed)
        } else {
            for window in settings.windows {
                let item = NSMenuItem(title: window.name, action: nil, keyEquivalent: "")
                // A symbol in front of the name says what the window is doing.
                windowItems[window.id] = item
                updateBadge(of: item, for: window.id)
                item.submenu = NSMenu()
                addWindowItems(to: item.submenu!, for: window)
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        // Pause everything, and later bring back only what this paused.
        let held = heldByPauseAll
        if held.isEmpty {
            // A window may be paused between now and the choice: `pauseAll` looks again.
            let item = ActionItem(L("全部暫停")) { [self] in pauseAll() }
            item.allowed = !playingWindows.isEmpty
            item.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)
            showShortcut(.pauseAll, on: item)
            menu.addItem(item)
        } else {
            let item = ActionItem(L("全部恢復播放")) { [self] in resumeAll() }
            item.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
            showShortcut(.pauseAll, on: item)
            menu.addItem(item)
        }
        let allItem = ActionItem(L("隱藏全部視窗##menu"), checked: allConcealed) { [self] in setAllConcealed(!allConcealed) }
        showShortcut(.toggleAll, on: allItem)
        menu.addItem(allItem)
        let cameraItem = ActionItem(L("隱藏攝影機##menu"), checked: camerasConcealed) { [self] in setCamerasConcealed(!camerasConcealed) }
        showShortcut(.toggleCameras, on: cameraItem)
        cameraItem.allowed = players.values.contains { $0.showsCamera }
        menu.addItem(cameraItem)
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("新增視窗…")) { [self] in
            openSettings()
            settingsModel?.add()
        })
        menu.addItem(ActionItem(L("設定…"), key: ",") { [self] in
            // In a window's own menu, its page; in the menu bar menu, the General page.
            openSettings(selecting: id, general: id == nil)
        })
        // The general switches, also in the settings.
        let options = NSMenuItem(title: L("選項"), action: nil, keyEquivalent: "")
        options.submenu = NSMenu()
        options.submenu?.addItem(ActionItem(L("貼齊格線##menu"), checked: settings.snapEnabled) { [self] in
            settings.snapEnabled.toggle()
        })
        options.submenu?.addItem(ActionItem(L("看不到時暫停##menu"), checked: settings.pauseWhenHidden) { [self] in
            settings.pauseWhenHidden.toggle()
        })
        options.submenu?.addItem(ActionItem(L("全螢幕時退到後面##menu"), checked: settings.yieldToFullScreen) { [self] in
            settings.yieldToFullScreen.toggle()
            applyFullScreenOption()
        })

        // Launch at login only works from an app bundle.
        if Bundle.main.bundleIdentifier != nil {
            let enabled = SMAppService.mainApp.status == .enabled
            options.submenu?.addItem(ActionItem(L("登入時啟動##menu"), checked: enabled) {
                do {
                    if enabled {
                        try SMAppService.mainApp.unregister()
                    } else {
                        try SMAppService.mainApp.register()
                    }
                } catch {
                    log(L("登入時啟動設定失敗：%@", error.localizedDescription))
                }
            })
        }
        menu.addItem(options)
        menu.addItem(.separator())
        if let problem = lastRunProblem {
            menu.addItem(ActionItem(L("⚠︎ 上次異常結束…")) { [self] in showLastRunProblem(problem) })
        }
        if Bundle.main.bundleIdentifier != nil, !Installer.isInstalled {
            menu.addItem(ActionItem(L("移到「應用程式」資料夾…")) { Installer.offer() })
        }
        if YTDLP.shared.locate() == nil {
            menu.addItem(ActionItem(L("安裝 yt-dlp")) { [self] in
                YTDLP.shared.install { [self] error in
                    if let error {
                        showAlert(L("yt-dlp 安裝失敗"), error)
                    }
                }
            })
        } else {
            menu.addItem(ActionItem(L("更新 yt-dlp")) { [self] in
                YTDLP.shared.update { [self] succeeded in
                    if !succeeded {
                        showAlert(L("yt-dlp 沒有更新"), L("詳細原因請看「除錯訊息」。"))
                    }
                }
            })
        }
        menu.addItem(ActionItem(L("除錯訊息")) { [self] in openDebugWindow() })
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("結束 Porthole"), key: "q") { [weak self] in self?.quit(nil) })
    }

    /// The commands that act on one window.
    /// - Parameter checked: whether the rest of the menu has a check mark.
    private func addWindowItems(to menu: NSMenu, for window: WindowConfig, checked: Bool = false) {
        let id = window.id
        guard let player = players[id] else { return }
        // Titles start further right when the menu has a column of check marks.
        let titleInset: CGFloat = checked || player.isMuted || window.allDesktops || window.showInfo ? 30 : 16
        // What is done most often.
        if player.isVisible, player.canPause {
            menu.addItem(ActionItem(player.userPaused || player.schedulePaused ? L("播放") : L("暫停")) { player.togglePause() })
        }
        if player.isVisible {
            // Stays large until this is chosen again, or the window is clicked.
            if player.frameBeforeZoom != nil {
                menu.addItem(ActionItem(L("還原大小")) { player.endZoom() })
            } else {
                menu.addItem(ActionItem(L("放大##menu")) { player.zoom(to: player.commandZoom, for: nil) })
            }
        }
        if player.isVisible {
            menu.addItem(ActionItem(L("隱藏視窗")) { player.hide() })
        } else {
            menu.addItem(ActionItem(L("顯示視窗##menu")) { player.show() })
        }

        // Only YouTube has sound; cameras are played without audio.
        if player.hasSound {
            menu.addItem(.separator())
            menu.addItem(VolumeMenuItem(
                volume: window.volume, muted: player.isSilent, leading: titleInset,
                onToggleMute: { player.toggleMute() },
                onVolume: { player.setVolume($0) }
            ))
            if player.hasYieldedSound {
                menu.addItem(ActionItem(L("改聽這個視窗")) { SoundFocus.shared.take(player) })
            }
            menu.addItem(ActionItem(L("靜音"), checked: player.isMuted) {
                // Muting, not asking for the sound back, whatever the state of the speaker.
                player.setMuted(!player.isMuted)
            })
        }

        // What it shows.
        menu.addItem(.separator())
        if player.isVisible, let choices = player.choiceMenu() {
            menu.addItem(ActionItem(L("選擇串流…")) { player.showPicker() })
            let item = NSMenuItem(title: L("切換串流"), action: nil, keyEquivalent: "")
            item.submenu = choices
            menu.addItem(item)
        }
        menu.addItem(ActionItem(L("重新連線")) {
            log(L("[%@] 手動重新連線", window.name))
            player.reconnect()
        })

        // How it looks.
        menu.addItem(.separator())
        let size = NSMenuItem(title: L("尺寸"), action: nil, keyEquivalent: "")
        size.submenu = NSMenu()
        for widget in WidgetSize.allCases {
            // Grid cells across × down, then the size in points (a Retina screen draws each with 2 × 2 pixels).
            let points = GridSpec().size(widget)
            let title = L("%@ × %@（%@ × %@ px）", widget.columns, widget.rows, Int(points.width), Int(points.height))
            size.submenu?.addItem(ActionItem(title, checked: window.widgetSize == widget) { [self] in
                settings.update(id) { $0.widgetSize = widget }
                player.applySize()
            })
        }
        menu.addItem(size)
        let zoom = NSMenuItem(title: L("放大尺寸##menu"), action: nil, keyEquivalent: "")
        zoom.submenu = NSMenu()
        for choice in HoldZoom.sizes {
            zoom.submenu?.addItem(ActionItem(choice.title, checked: window.holdZoom == choice) { [self] in
                settings.update(id) { $0.holdZoom = choice }
            })
        }
        zoom.submenu?.addItem(.separator())
        zoom.submenu?.addItem(ActionItem(L("放大時解除靜音"), checked: window.unmuteWhenLarge) { [self] in
            updateWindow(id) { $0.unmuteWhenLarge.toggle() }
        })
        menu.addItem(zoom)
        let fill = NSMenuItem(title: L("畫面##menu"), action: nil, keyEquivalent: "")
        fill.submenu = NSMenu()
        for mode in FillMode.allCases {
            fill.submenu?.addItem(ActionItem(mode.title, checked: window.fillMode == mode) { [self] in
                settings.update(id) { $0.fillMode = mode }
                player.applyFillMode()
            })
        }
        menu.addItem(fill)
        let level = NSMenuItem(title: L("視窗層級##menu"), action: nil, keyEquivalent: "")
        level.submenu = NSMenu()
        for mode in WindowLevelMode.allCases {
            level.submenu?.addItem(ActionItem(mode.title, checked: window.level == mode) { [self] in
                settings.update(id) { $0.level = mode }
                player.applyLevel()
            })
        }
        menu.addItem(level)
        menu.addItem(ActionItem(L("顯示在所有桌面##menu"), checked: window.allDesktops) { [self] in
            settings.update(id) { $0.allDesktops.toggle() }
            player.applyLevel()
        })
        menu.addItem(ActionItem(L("顯示串流資訊##menu"), checked: window.showInfo) { [self] in
            settings.update(id) { $0.showInfo.toggle() }
            player.applyShowInfo()
        })

        menu.addItem(.separator())
        menu.addItem(ActionItem(L("設定此視窗…")) { [self] in openSettings(selecting: id) })
        menu.addItem(ActionItem(L("移除此視窗…")) { [self] in remove(id) })
    }

    // MARK: - Pausing and putting away every window

    private var playingWindows: [UUID: PlayerWindowController] {
        players.filter { $0.value.isVisible && $0.value.canPause && !$0.value.userPaused && !$0.value.schedulePaused }
    }

    private var heldByPauseAll: Set<UUID> {
        settings.pausedByAll.filter { players[$0]?.userPaused == true }
    }

    /// Pauses everything that plays, to bring back later only what this paused.
    private func pauseAll() {
        let playing = playingWindows
        guard !playing.isEmpty else { return }
        settings.pausedByAll = Set(playing.keys)
        playing.values.forEach { $0.togglePause() }
        log(L("全部暫停：%@ 個視窗", playing.count))
    }

    private func resumeAll() {
        let held = heldByPauseAll
        settings.pausedByAll = []
        held.forEach { players[$0]?.togglePause(byUser: false) }
        log(L("全部恢復播放：%@ 個視窗", held.count))
    }

    private func togglePauseAll() {
        heldByPauseAll.isEmpty ? pauseAll() : resumeAll()
    }

    private var allConcealed = false
    private var camerasConcealed = false

    private func setAllConcealed(_ on: Bool) {
        allConcealed = on
        log(on ? L("暫時隱藏全部視窗") : L("顯示暫時隱藏的視窗"))
        players.values.forEach { $0.setConcealed(.all, on) }
    }

    private func setCamerasConcealed(_ on: Bool) {
        camerasConcealed = on
        log(on ? L("暫時隱藏攝影機") : L("顯示暫時隱藏的攝影機"))
        players.values.forEach { $0.setConcealed(.cameras, on && $0.showsCamera) }
    }

    /// Puts away the windows outside their schedule, and brings back those inside it.
    private func applySchedules() {
        let now = Date()
        for player in players.values {
            let schedule = player.config.schedule
            player.setConcealed(.schedule, schedule?.hides(at: now) ?? false)
            player.setOutsidePlayTimes(schedule?.pauses(at: now) ?? false)
        }
    }

    private func showShortcut(_ action: HotKeyAction, on item: NSMenuItem) {
        guard settings.hotKeysEnabled, let shortcut = settings.shortcut(for: action),
              !failedShortcuts.contains(shortcut), let key = shortcut.menuKey else { return }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = shortcut.modifierFlags
    }

    /// Shortcuts another app holds.
    private var failedShortcuts: Set<Shortcut> = []

    private let hotKeys = HotKeys()

    private func applyFullScreenOption() {
        if settings.yieldToFullScreen { fullScreen.start() } else { fullScreen.stop() }
    }

    private func applyHotKeys() {
        // While a shortcut is being recorded, the keys go to the recorder, not to what they did.
        guard settings.hotKeysEnabled, settingsModel?.recording == nil else {
            hotKeys.unregister()
            return
        }
        let list: [(Shortcut, () -> Void)] = HotKeyAction.allCases.compactMap { action in
            guard let shortcut = settings.shortcut(for: action) else { return nil }
            return (shortcut, { [weak self] in self?.runShortcut(action) })
        }
        failedShortcuts = hotKeys.register(list)
        settingsModel?.failedShortcuts = failedShortcuts
    }

    private func runShortcut(_ action: HotKeyAction) {
        switch action {
        case .toggleAll: setAllConcealed(!allConcealed)
        case .toggleCameras: setCamerasConcealed(!camerasConcealed)
        case .pauseAll: togglePauseAll()
        }
    }

    // MARK: - porthole:// commands

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(run)
    }

    private func run(_ url: URL) {
        guard let command = RemoteCommand(url: url) else {
            return log(L("看不懂的指令：%@", url.host ?? url.absoluteString))
        }
        run(command)
    }

    private func run(_ command: RemoteCommand) {
        let targets: [PlayerWindowController]
        switch command.target {
        case .all:
            targets = settings.windows.compactMap { players[$0.id] }
        case .window(let name):
            let found = settings.windows.filter { $0.name == name || $0.id.uuidString.lowercased() == name.lowercased() }
            guard !found.isEmpty else { return log(L("指令 %@：沒有叫「%@」的視窗", command.action.rawValue, name)) }
            targets = found.compactMap { players[$0.id] }
        }
        if command.action != .cameras {
            log(L("指令 %@：%@", command.action.rawValue, targets.map(\.config.name).joined(separator: L("、"))))
        }
        switch command.action {
        case .show:
            targets.forEach { player in updateWindow(player.id) { $0.hidden = false } }
        case .hide:
            targets.forEach { player in updateWindow(player.id) { $0.hidden = true } }
        case .toggle:
            targets.forEach { player in updateWindow(player.id) { $0.hidden.toggle() } }
        case .pause:
            if command.target == .all { return pauseAll() }
            // Not a window paused outside its times: pausing it would play it.
            targets.filter { $0.isVisible && $0.canPause && !$0.userPaused && !$0.schedulePaused }.forEach { $0.togglePause() }
        case .resume:
            if command.target == .all { return resumeAll() }
            // Played by name, a window becomes the one heard; played all at once, none does.
            let byName = command.target != .all
            targets.filter { $0.userPaused }.forEach { $0.togglePause(byUser: byName) }
        case .zoom:
            for player in targets {
                guard player.isVisible else {
                    log(L("[%@] 沒有顯示在畫面上，不放大", player.config.name))
                    continue
                }
                player.zoom(to: command.size ?? player.commandZoom, for: command.seconds)
            }
        case .unzoom:
            targets.forEach { $0.endZoom() }
        case .reconnect:
            targets.forEach { $0.reconnect() }
        case .mute:
            // Muting, even a window that yielded its sound, which toggling would ask the sound back for.
            targets.filter { !$0.isMuted }.forEach { $0.setMuted(true) }
        case .unmute:
            // Only windows that can make a sound; the others would just silence the one that does.
            // By name, a window that yielded its sound asks for it back, as its speaker would.
            let muted = targets.filter { ($0.isMuted || (command.target != .all && $0.hasYieldedSound)) && ($0.hasSound || $0.isYouTube) }
            if command.target == .all {
                // Every window's sound on: the order they last had it in says which one is heard.
                SoundFocus.shared.withoutTaking { muted.forEach { $0.toggleMute() } }
            } else {
                muted.forEach { $0.toggleMute() }
            }
        case .cameras:
            switch command.cameraAction {
            case .hide: setCamerasConcealed(true)
            case .show: setCamerasConcealed(false)
            default: setCamerasConcealed(!camerasConcealed)
            }
        }
    }

    // MARK: - Home Assistant

    private var homeAssistantWindows: [HomeAssistantWindow] {
        settings.windows.compactMap { config in
            guard let player = players[config.id] else { return nil }
            return HomeAssistantWindow(
                id: config.id, name: config.name, shown: !config.hidden, visible: player.isVisible,
                enlarged: player.frameBeforeZoom != nil, playing: player.isPlayingForGroup, canPlay: player.isVisible && player.canPause,
                muted: player.isMuted, hasSound: player.hasSound || player.isYouTube,
                volume: Int((config.volume * 100).rounded())
            )
        }
    }

    private func run(_ command: HomeAssistantCommand) {
        guard let player = players[command.window] else { return }
        let action: RemoteCommand.Action
        switch (command.control, command.value) {
        case (.show, .on(let on)): action = on ? .show : .hide
        case (.play, .on(true)):
            // As pressing play on the window: also outside its play times, which `resume` leaves alone.
            guard player.userPaused || player.schedulePaused else { return }
            log(L("指令 %@：%@", RemoteCommand.Action.resume.rawValue, player.config.name))
            return player.togglePause()
        case (.play, .on(false)): action = .pause
        case (.mute, .on(let on)): action = on ? .mute : .unmute
        case (.volume, .volume(let volume)):
            // Only the volume: a muted window stays muted. At nothing it is muted, as with the slider.
            if volume < 0.03 { return player.setMuted(true) }
            return updateWindow(player.id) { $0.volume = volume }
        case (.zoom, .on(true)): return player.zoom(to: player.commandZoom, for: nil)
        case (.zoom, .on(false)): action = .unzoom
        case (.reconnect, _): action = .reconnect
        default: return
        }
        run(RemoteCommand(action: action, target: .window(player.id.uuidString)))
    }

    private func showAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Other windows

    /// Changes a window's saved settings and makes the window follow, whatever was changed.
    private func updateWindow(_ id: UUID, _ change: (inout WindowConfig) -> Void) {
        guard let old = settings.window(id) else { return }
        settings.update(id, change)
        guard let new = settings.window(id), let player = players[id] else { return }
        if old.hidden != new.hidden {
            if new.hidden {
                player.hide()
            } else {
                player.show()
            }
        }
        if old.widgetSize != new.widgetSize { player.applySize() }
        if old.fillMode != new.fillMode { player.applyFillMode() }
        if old.cameraDetail != new.cameraDetail { player.updatePreferredResolution() }
        if old.level != new.level || old.allDesktops != new.allDesktops { player.applyLevel() }
        if old.showInfo != new.showInfo { player.applyShowInfo() }
        if old.volume != new.volume || old.muted != new.muted { player.soundSettingsChanged() }
        // Already shown larger: at once.
        if old.unmuteWhenLarge != new.unmuteWhenLarge, player.frameBeforeZoom != nil {
            player.setHeardWhileLarge(new.unmuteWhenLarge)
        }
        if old.schedule != new.schedule { applySchedules() }
        if old.slideInterval != new.slideInterval { player.scheduleSlide() }
        if old.group != new.group { SoundFocus.shared.refresh() }
    }

    /// Opens the settings on a window's page, on the General page, or where they were left.
    private func openSettings(selecting id: UUID? = nil, general: Bool = false) {
        if settingsWindow == nil {
            let model = SettingsModel(store: settings) { [weak self] changed in
                guard let self else { return }
                // A window made just now starts on its own when it is shown.
                let existing = Set(self.players.keys)
                self.syncWindows()
                for id in changed where existing.contains(id) {
                    self.players[id]?.addressChanged()
                }
                // A window may have gained or lost a camera.
                if self.camerasConcealed { self.setCamerasConcealed(true) }
            }
            model.updateWindow = { [weak self] id, change in self?.updateWindow(id, change) }
            model.hotKeysChanged = { [weak self] in self?.applyHotKeys() }
            model.fullScreenOptionChanged = { [weak self] in self?.applyFullScreenOption() }
            model.groupsChanged = { SoundFocus.shared.refresh() }
            model.languageChanged = { [weak self] in self?.redrawSettings() }
            model.relaunch = { [weak self] in self?.relaunch() }
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = model.title
            model.titleChanged = { [weak window] in window?.title = $0 }
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            // Where it was last left, across launches; macOS moves it onto a screen still there.
            window.setFrameAutosaveName("Settings")
            settingsModel = model
            settingsWindow = window
            // A recording left open when the window goes would hold the shortcuts off.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.stopRecording() }
            }
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.stopRecording() }
            }
        } else if settingsWindow?.isVisible == false {
            // Reopening starts from what is saved, not from abandoned edits.
            settingsModel?.reload()
        }
        if let id {
            settingsModel?.showGeneral = false
            settingsModel?.selection = id
        } else if general || settingsModel?.selection == nil {
            settingsModel?.showGeneral = true
            settingsModel?.selection = nil
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func openDebugWindow() {
        debugWindow.summaryProvider = { [weak self] in
            guard let self else { return "" }
            return self.settings.windows
                .compactMap { self.players[$0.id]?.summary() }
                .joined(separator: "\n")
        }
        debugWindow.show()
    }

    /// The app has no menu bar, but text fields only get Cut, Copy and Paste shortcuts from a main menu.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let app = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(withTitle: L("結束 Porthole"), action: #selector(AppDelegate.quit(_:)), keyEquivalent: "q")
        main.addItem(app)

        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: L("編輯"))
        edit.submenu?.addItem(withTitle: L("還原"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.submenu?.addItem(withTitle: L("重做"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.submenu?.addItem(.separator())
        edit.submenu?.addItem(withTitle: L("剪下"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.submenu?.addItem(withTitle: L("拷貝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.submenu?.addItem(withTitle: L("貼上"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.submenu?.addItem(withTitle: L("全選"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(edit)

        let window = NSMenuItem()
        window.submenu = NSMenu(title: L("視窗##singular"))
        window.submenu?.addItem(withTitle: L("關閉"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(window)
        return main
    }
}
