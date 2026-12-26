import AppKit
import GridSnap
import ServiceManagement

// The menu bar menu, and the menu of each window.
extension AppDelegate {
    // MARK: While the menu is open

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
        let measuring = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.measure() }
        measuring.tolerance = 0.5
        RunLoop.main.add(measuring, forMode: .common)
        trafficTimer = measuring
        // Bring the figures up to date, graphics included, now that they are on screen. Twice:
        // a reading taken a moment ago makes the first one a no-op, and the app's own
        // graphics share needs two readings to be a rate.
        measure()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.badgeTimer != nil else { return }
            self.measure()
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

    /// Measures the traffic and the resources used, and shows them in the open menu.
    func measure() {
        // The graphics figures are only read while the menu that shows them is open.
        let watching = badgeTimer != nil || TestHooks.flag("--traffic")
        guard traffic.measure(players, includeGPU: watching) else { return }
        trafficItem?.title = traffic.internet.title(L("外網"))
        dailyItem?.title = traffic.local.title(L("內網"))
        resourceItem?.title = traffic.resourceTitle
    }

    // MARK: What the menu holds

    // The status item menu is rebuilt each time so the check marks are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        populate(menu, for: nil)
    }

    /// Fills the menu. With a window id (right-click on that window) its commands come
    /// first; in the menu bar every window gets a submenu.
    func populate(_ menu: NSMenu, for id: UUID?) {
        if id == nil { addFigures(to: menu) }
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
        addItemsForEveryWindow(to: menu)
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("新增視窗…")) { [self] in
            openSettings()
            settingsModel?.add()
        })
        menu.addItem(ActionItem(L("設定…"), key: ",") { [self] in
            // In a window's own menu, its page; in the menu bar menu, the General page.
            openSettings(selecting: id, general: id == nil)
        })
        addOptions(to: menu)
        menu.addItem(.separator())
        addUpkeepItems(to: menu)
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("結束 Porthole"), key: "q") { [weak self] in self?.quit(nil) })
    }

    /// Traffic and resources used, at the top of the menu bar menu.
    private func addFigures(to menu: NSMenu) {
        let item = NSMenuItem(title: traffic.internet.title(L("外網")), action: nil, keyEquivalent: "")
        item.isEnabled = false
        trafficItem = item
        menu.addItem(item)
        let daily = NSMenuItem(title: traffic.local.title(L("內網")), action: nil, keyEquivalent: "")
        daily.isEnabled = false
        dailyItem = daily
        menu.addItem(daily)
        let resource = NSMenuItem(title: traffic.resourceTitle, action: nil, keyEquivalent: "")
        resource.isEnabled = false
        resourceItem = resource
        menu.addItem(resource)
        menu.addItem(.separator())
    }

    private func addItemsForEveryWindow(to menu: NSMenu) {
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
    }

    private func addOptions(to menu: NSMenu) {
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
    }

    /// Problems, installing, yt-dlp and the log.
    private func addUpkeepItems(to menu: NSMenu) {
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
        addLookItems(to: menu, for: window, player: player)

        menu.addItem(.separator())
        menu.addItem(ActionItem(L("設定此視窗…")) { [self] in openSettings(selecting: id) })
        menu.addItem(ActionItem(L("移除此視窗…")) { [self] in remove(id) })
    }

    /// Size, picture, level and the like.
    private func addLookItems(to menu: NSMenu, for window: WindowConfig, player: PlayerWindowController) {
        let id = window.id
        let size = NSMenuItem(title: L("尺寸"), action: nil, keyEquivalent: "")
        size.submenu = NSMenu()
        for widget in WidgetSize.allCases {
            // Grid cells across × down, then the size in points (a Retina screen draws each with 2 × 2 pixels).
            let points = WidgetGrid.shared.spec.size(widget)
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
    }

    private func showShortcut(_ action: HotKeyAction, on item: NSMenuItem) {
        guard settings.hotKeysEnabled, let shortcut = settings.shortcut(for: action),
              !failedShortcuts.contains(shortcut), let key = shortcut.menuKey else { return }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = shortcut.modifierFlags
    }
}
