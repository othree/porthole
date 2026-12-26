import AppKit

// What the debug build can be told to do at launch, for testing without a person at the Mac.
// The switches are listed in DEVELOPMENT.md; `TestHooks` ignores them in the released app.
extension AppDelegate {
    func runTestHooks() {
        hookAddresses()
        hookWidgets()
        hookMouse()
        hookConditions()
        hookViews()
        hookLogs()
    }

    /// Addresses and commands that arrive as a person or another app would send them.
    private func hookAddresses() {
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
    }

    /// The widgets on the desktop.
    private func hookWidgets() {
        // PORTHOLE_WIDGETS="seconds:pitch" acts as if the desktop had widgets of that grid; 0 is none, for testing.
        for part in (TestHooks.value("PORTHOLE_WIDGETS") ?? "").split(separator: " ") {
            let numbers = part.split(separator: ":").compactMap { Double($0) }
            guard numbers.count == 2 else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + numbers[0]) {
                WidgetGrid.shared.widgetFrames = {
                    guard numbers[1] > 0, let area = NSScreen.main?.widgetArea else { return [] }
                    let origin = CGPoint(x: area.minX + 8, y: area.minY + 8)
                    return [CGRect(origin: origin, size: CGSize(width: numbers[1] * 2, height: numbers[1]))]
                }
                WidgetGrid.shared.measure()
            }
        }
    }

    /// Presses with a key down, waits longer than a hold takes, then drags 187 points left and lets go.
    private func testMove(_ player: PlayerWindowController, with key: NSEvent.ModifierFlags) {
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: key, timestamp: 0, windowNumber: player.panel.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        log(L("（測試）移動前 %@", "\(player.panel.frame)"))
        player.videoView.mouseDown(with: event(.leftMouseDown))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            // As if the pointer, which stays where it is, had come from further right.
            player.dragStart?.mouse.x += 187
            player.videoView.mouseDragged(with: event(.leftMouseDragged))
            player.videoView.mouseUp(with: event(.leftMouseUp))
            log(L("（測試）移動後 %@", "\(player.panel.frame)"))
        }
    }

    /// The mouse, the menus and pausing.
    private func hookMouse() {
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
                case "move", "movefree":
                    self?.testMove(player, with: bits[1] == "move" ? .command : .option)
                default: break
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
    }

    /// Things that happen to the app: a locked screen, a crash, being removed.
    private func hookConditions() {
        // PORTHOLE_DARK=from,to acts as if the screen were locked between those seconds, for testing.
        if let times = TestHooks.value("PORTHOLE_DARK")?.split(separator: ",").compactMap({ Double($0) }), times.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + times[0]) { [self] in
                players.values.forEach { $0.screenWentDark(Notification(name: PlayerWindowController.screenLocked)) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + times[1]) { [self] in
                players.values.forEach { $0.screenCameBack(Notification(name: PlayerWindowController.screenUnlocked)) }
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
        // `Porthole --install-yt-dlp` does what the menu item does, for use from a terminal.
        if TestHooks.flag("--install-yt-dlp") {
            YTDLP.shared.install { _ in }
        }
    }

    /// Windows opened and drawn into pictures.
    private func hookViews() {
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

    /// Figures written to the log.
    private func hookLogs() {
        // `Porthole --traffic` writes the figure to the log, for testing without opening the menu.
        if TestHooks.flag("--traffic") {
            let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.measure() }
            timer.tolerance = 0.5
            let logTimer = Timer.scheduledTimer(withTimeInterval: 9, repeats: true) { [weak self] _ in
                guard let self else { return }
                log(self.traffic.internet.title(L("外網")))
                log(self.traffic.local.title(L("內網")))
                log(self.traffic.resourceTitle)
            }
            logTimer.tolerance = 1
        }
    }

    private static var lastSoundLog = ""

    /// `--sound-log` writes who is heard whenever it changes.
    func logSoundIfTesting() {
        guard TestHooks.flag("--sound-log") else { return }
        let state = settings.windows.compactMap { players[$0.id] }.map { player in
            let sound = player.isMuted ? "muted" : player.hasYieldedSound ? "yielded" : SoundFocus.shared.heard(beside: player) == player.id ? "HEARD" : "on"
            // What the system player really does, not only what it was told.
            let real = player.player.map { $0.isMuted ? "/silent" : String(format: "/%.2f", $0.volume) } ?? ""
            return "\(player.config.name)=\(player.userPaused ? "paused" : "playing")/\(sound)\(real)"
        }.joined(separator: " ")
        if state != Self.lastSoundLog { log("(test) " + state); Self.lastSoundLog = state }
    }
}
