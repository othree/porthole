import AppKit
import StreamSource

/// Starts and ends the app, and owns what lives as long as it does. What it does in between is in
/// its extensions: the windows, the menus, the commands, and the test hooks.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = SettingsStore.shared
    private var statusDropTarget: StatusDropTarget?
    var statusItem: NSStatusItem!
    /// The total of all streams, measured every few seconds and shown at the top of the menu bar menu.
    var trafficItem: NSMenuItem?
    var dailyItem: NSMenuItem?
    var resourceItem: NSMenuItem?
    /// The window rows of the open menu bar menu, whose symbols are kept moving and current.
    var windowItems: [UUID: NSMenuItem] = [:]
    var badgeTimer: Timer?
    var badgeFrame = 0
    var trafficTimer: Timer?
    private var quitSignals: [DispatchSourceSignal] = []
    var quitting = false
    /// The last run, if it ended without quitting. Shown in the menu until looked at.
    var lastRunProblem: RunRecord.Problem?
    /// One controller per configured window.
    var players: [UUID: PlayerWindowController] = [:]
    let fullScreen = FullScreenWatch()
    var settingsWindow: NSWindow?
    var settingsModel: SettingsModel?
    private let mediaKeys = MediaKeys()
    lazy var debugWindow = DebugWindowController()
    /// Every window put away for now, by the shortcut, the menu or a command; and only the cameras.
    var allConcealed = false
    var camerasConcealed = false
    /// Shortcuts another app holds.
    var failedShortcuts: Set<Shortcut> = []
    let hotKeys = HotKeys()
    let traffic = TrafficMeter()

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

        setUpStatusItem()
        // Posters are only for paused windows; anything else in the folder is a leftover.
        // Every window may have one: paused windows show theirs until played, the others
        // show the picture they had when the app quit while they connect.
        // A hidden window's would be out of date by the time it is shown.
        Poster.removeAll(except: Set(settings.windows.filter { !$0.hidden }.map(\.id)))
        quitWhenToldTo()
        pruneStreamTitles()
        setUpSoundFocus()
        watchWidgetGrid()
        syncWindows()
        YTDLP.shared.updateIfDue()
        NetworkWatch.shared.start()
        DispatchQueue.global(qos: .background).async {
            ImageCache.clean()
            PrivateFile.tighten(AppFolder.url.appendingPathComponent("posters"))
        }
        startServices()
        watchSound()
        applyHotKeys()
        watchFullScreen()
        startTimers()
        if !settings.windows.isEmpty, settings.windows.allSatisfy({ settings.url(for: $0.id).isEmpty }) {
            openSettings()
        }
        runTestHooks()
    }

    private func setUpStatusItem() {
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

    private func quitWhenToldTo() {
        // Being told to quit from outside (an update, a logout, `kill`) is an ordinary quit,
        // so that what must be done on the way out is done.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                // Not from inside this handler: quitting waits on the main queue for the
                // windows' pictures, and this handler is running on it.
                RunLoop.main.perform { self?.quit(nil) }
            }
            source.resume()
            quitSignals.append(source)
        }
    }

    private func setUpSoundFocus() {
        // One window is heard at a time; the others yield their sound until it stops.
        // Set before the windows are made, so their first moments follow the rules too.
        SoundFocus.shared.windows = { [weak self] in
            guard let self else { return [] }
            return self.settings.windows.compactMap { self.players[$0.id] }
        }
        SoundFocus.shared.enabled = { [weak self] in self?.settings.oneSoundAtATime ?? true }
        SoundFocus.shared.groups = { [weak self] in self?.settings.groups ?? [] }
    }

    /// Protect and Home Assistant, and what they need to hear about the Mac.
    private func startServices() {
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
    }

    private func watchSound() {
        // Play/pause, next and previous keys go to the window playing with sound on.
        mediaKeys.windows = { [weak self] in self.map { Array($0.players.values) } ?? [] }
        let soundTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            // What no other change caught, such as a window put away, is caught here.
            SoundFocus.shared.refresh()
            self?.logSoundIfTesting()
            self?.mediaKeys.update()
            HomeAssistantLink.shared.update()
        }
        soundTimer.tolerance = 0.25
    }

    private func watchFullScreen() {
        fullScreen.isNeeded = { [weak self] in
            self?.players.values.contains { $0.config.level == .floating && $0.panel.isVisible } ?? false
        }
        fullScreen.onChange = { [weak self] covered in
            self?.players.values.forEach { player in
                player.setSteppedAside(player.panel.screen.map { covered.contains($0.frame) } ?? false)
            }
        }
        applyFullScreenOption()
    }

    /// The windows keep to the grid of the desktop's widgets. Nothing tells when those change,
    /// so they are measured now and then, and when the screens change or the Mac wakes.
    private func watchWidgetGrid() {
        WidgetGrid.shared.onChange = { [weak self] in self?.gridChanged(from: $0, to: $1) }
        WidgetGrid.shared.measure()
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in WidgetGrid.shared.measure() }
        timer.tolerance = 10
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in WidgetGrid.shared.measure() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in WidgetGrid.shared.measure() }
    }

    private func startTimers() {
        // Windows come and go with their schedules. Checked often, so a change shows within the minute.
        let scheduleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.applySchedules() }
        scheduleTimer.tolerance = 3
        // Windows that fell back on the embedded player try the system player again now and then.
        let fallbackTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.players.values.forEach { $0.retryNativeIfLongOnFallback() }
        }
        fallbackTimer.tolerance = 10
        // Keep yt-dlp current while the app stays open for days.
        let updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in YTDLP.shared.updateIfDue() }
        updateTimer.tolerance = 600
    }

    // MARK: - Quitting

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

    /// Quits, and opens the app again once this copy has gone.
    func relaunch() {
        let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, Bundle.main.bundlePath]
        try? process.run()
        quit(nil)
    }

    /// Stops every window and connection, before the app's files are taken away.
    func prepareForUninstall() {
        settingsWindow?.close()
        ProtectClient.shared.stop()
        for player in players.values { player.close() }
        players = [:]
    }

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
    func showLastRunProblem(_ problem: RunRecord.Problem) {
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
