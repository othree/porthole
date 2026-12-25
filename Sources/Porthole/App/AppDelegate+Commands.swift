import AppKit

// What is asked of the windows from outside them: shortcuts, porthole:// addresses and Home Assistant.
extension AppDelegate {
    // MARK: Pausing and putting away every window

    var playingWindows: [UUID: PlayerWindowController] {
        players.filter { $0.value.isVisible && $0.value.canPause && !$0.value.userPaused && !$0.value.schedulePaused }
    }

    var heldByPauseAll: Set<UUID> {
        settings.pausedByAll.filter { players[$0]?.userPaused == true }
    }

    /// Pauses everything that plays, to bring back later only what this paused.
    func pauseAll() {
        let playing = playingWindows
        guard !playing.isEmpty else { return }
        settings.pausedByAll = Set(playing.keys)
        playing.values.forEach { $0.togglePause() }
        log(L("全部暫停：%@ 個視窗", playing.count))
    }

    func resumeAll() {
        let held = heldByPauseAll
        settings.pausedByAll = []
        held.forEach { players[$0]?.togglePause(byUser: false) }
        log(L("全部恢復播放：%@ 個視窗", held.count))
    }

    private func togglePauseAll() {
        heldByPauseAll.isEmpty ? pauseAll() : resumeAll()
    }

    func setAllConcealed(_ on: Bool) {
        allConcealed = on
        log(on ? L("暫時隱藏全部視窗") : L("顯示暫時隱藏的視窗"))
        players.values.forEach { $0.setConcealed(.all, on) }
    }

    func setCamerasConcealed(_ on: Bool) {
        camerasConcealed = on
        log(on ? L("暫時隱藏攝影機") : L("顯示暫時隱藏的攝影機"))
        players.values.forEach { $0.setConcealed(.cameras, on && $0.showsCamera) }
    }

    // MARK: Shortcuts

    func applyHotKeys() {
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

    // MARK: porthole:// commands

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(run)
    }

    func run(_ url: URL) {
        guard let command = RemoteCommand(url: url) else {
            return log(L("看不懂的指令：%@", url.host ?? url.absoluteString))
        }
        run(command)
    }

    func run(_ command: RemoteCommand) {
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

    // MARK: Home Assistant

    var homeAssistantWindows: [HomeAssistantWindow] {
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

    func run(_ command: HomeAssistantCommand) {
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
}
