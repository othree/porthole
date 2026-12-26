import AppKit
import GridSnap
import StreamSource
import SwiftUI

// The player windows, the settings window and the debug window.
extension AppDelegate {
    // MARK: Player windows

    /// Makes the open windows match the settings: opens new ones, closes removed ones.
    func syncWindows() {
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

    func remove(_ id: UUID) {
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

    /// Changes a window's saved settings and makes the window follow, whatever was changed.
    func updateWindow(_ id: UUID, _ change: (inout WindowConfig) -> Void) {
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

    /// Puts away the windows outside their schedule, and brings back those inside it.
    func applySchedules() {
        let now = Date()
        for player in players.values {
            let schedule = player.config.schedule
            player.setConcealed(.schedule, schedule?.hides(at: now) ?? false)
            player.setOutsidePlayTimes(schedule?.pauses(at: now) ?? false)
        }
    }

    /// Every window goes to the same cell of the new grid, at its new size.
    func gridChanged(from old: GridSpec, to new: GridSpec) {
        settings.movePositions(from: old, to: new)
        players.values.forEach { $0.gridChanged() }
        // The sizes shown in the settings.
        settingsModel?.objectWillChange.send()
    }

    func applyFullScreenOption() {
        if settings.yieldToFullScreen { fullScreen.start() } else { fullScreen.stop() }
    }

    // MARK: Settings and debug windows

    /// Opens the settings on a window's page, on the General page, or where they were left.
    func openSettings(selecting id: UUID? = nil, general: Bool = false) {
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

    /// Draws the settings window again, after the app's language changed.
    private func redrawSettings() {
        guard let window = settingsWindow, let model = settingsModel else { return }
        DispatchQueue.main.async {
            window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
            window.title = model.title
        }
    }

    func openDebugWindow() {
        debugWindow.summaryProvider = { [weak self] in
            guard let self else { return "" }
            return self.settings.windows
                .compactMap { self.players[$0.id]?.summary() }
                .joined(separator: "\n")
        }
        debugWindow.show()
    }

    func showAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
