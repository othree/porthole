import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

// Where the window sits and how it looks: level, size, fill mode, position, dragging on the grid.

extension PlayerWindowController {
    // MARK: - Appearance

    func applyLevel() {
        switch config.level {
        case .floating where steppedAside:
            // Just under ordinary windows: moving to a full-screen app's desktop would otherwise bring it in front.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        case .floating:
            panel.level = .floating
        case .normal:
            panel.level = .normal
        case .desktop:
            // Desktop widgets sit two levels above the desktop icons.
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 2)
        }
        // On every desktop and above full-screen apps, staying put in Mission Control; or on one desktop only.
        // While behind a full-screen app, it stays off that app's own desktop too.
        panel.collectionBehavior = config.allDesktops
            ? (steppedAside ? [.canJoinAllSpaces, .stationary, .ignoresCycle]
                            : [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle])
            : [.managed, .ignoresCycle]
    }

    /// Steps behind another app's full-screen window, or comes back on top. Only windows kept on top do this.
    func setSteppedAside(_ aside: Bool) {
        let aside = aside && config.level == .floating
        guard aside != steppedAside else { return }
        steppedAside = aside
        guard frameBeforeZoom == nil else { return }  // A zoom keeps its own level; it is set again when it ends.
        applyLevel()
        if aside {
            panel.orderBack(nil)
            log(L("[%@] 別的 app 全螢幕，視窗退到後面", config.name))
        } else if panel.isVisible {
            panel.orderFront(nil)
            log(L("[%@] 全螢幕結束，視窗回到最上層", config.name))
        }
    }

    func applyFillMode() {
        let gravity: AVLayerVideoGravity = config.fillMode == .fill ? .resizeAspectFill : .resizeAspect
        stream.displayLayer.videoGravity = gravity
        playerLayer?.videoGravity = gravity
        stillImage?.fill = config.fillMode == .fill
        // The YouTube page bakes the fill mode into its layout; other pages know nothing of it.
        if webView != nil, youtubeMode == .embedded, panel.isVisible {
            startSource()
        }
        updatePreferredResolution()
    }

    /// Resizes to the current widget size, keeping the window by the same screen corner.
    func applySize() {
        endZoom(animated: false)
        let size = spec.size(config.widgetSize)
        guard let screen = currentScreen() else { return }
        let position = StickyPosition(frame: panel.frame, area: screen.widgetArea)
        let origin = position.origin(size: size, in: screen.widgetArea)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
        savePosition()
        updatePreferredResolution()
    }

    /// Takes the size and place that go with a changed grid; the saved position is already on it.
    func gridChanged() {
        endZoom(animated: false)
        restorePosition()
        updatePreferredResolution()
    }

    // MARK: - Position

    /// The screen the window is on. Nil in the moment a Mac has no screen at all, such as
    /// while displays are being rearranged or the lid closes on an unplugged monitor.
    func currentScreen() -> NSScreen? {
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Remembers where the window is on its screen.
    ///
    /// - Parameter movedByApp: the window was put on this screen because its own is not
    ///   connected. The screen it belongs on is then left as it was, so the window goes
    ///   back there when that screen returns; a monitor that wakes late is the usual case.
    func savePosition(movedByApp: Bool = false) {
        guard let screen = currentScreen() else { return }
        let position = StickyPosition(frame: panel.frame, area: screen.widgetArea)
        settings.update(id) {
            $0.positions[screen.stableID] = position
            if !movedByApp || $0.lastScreenID == nil {
                $0.lastScreenID = screen.stableID
            }
        }
    }

    /// Puts the window back where it was on its screen, or on the main screen when that one is gone.
    func restorePosition() {
        let screens = NSScreen.screens
        let config = config
        guard let screen = screens.first(where: { $0.stableID == config.lastScreenID })
            ?? NSScreen.main ?? screens.first
        else { return }
        let size = spec.size(config.widgetSize)
        let saved = config.positions[screen.stableID]
        let position = saved ?? freePosition(for: size, on: screen)
        let origin = position.origin(size: size, in: screen.widgetArea)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
        if saved == nil {
            // Remember the chosen cell so the window does not move when others come and go.
            savePosition(movedByApp: screen.stableID != config.lastScreenID)
        }
    }

    /// The first grid cell, going down from the top right corner, where a window of `size`
    /// does not cover another video window.
    func freePosition(for size: CGSize, on screen: NSScreen) -> StickyPosition {
        let edge = spec.margin + spec.inset
        let area = screen.widgetArea
        let taken = otherFrames?() ?? []
        let rows = max(1, Int((area.height - 2 * spec.margin) / spec.pitch))
        let columns = max(1, Int((area.width - 2 * spec.margin) / spec.pitch))
        for column in 0..<columns {
            for row in 0..<rows {
                let position = StickyPosition(
                    corner: .topRight,
                    dx: edge + CGFloat(column) * spec.pitch,
                    dy: edge + CGFloat(row) * spec.pitch
                )
                let frame = CGRect(origin: position.origin(size: size, in: area), size: size)
                // Skip cells where the window would be pushed back inside the area.
                guard abs(area.maxY - frame.maxY - position.dy) < 0.5, abs(area.maxX - frame.maxX - position.dx) < 0.5 else { continue }
                if !taken.contains(where: { $0.intersects(frame) }) {
                    return position
                }
            }
        }
        return StickyPosition(corner: .topRight, dx: edge, dy: edge)
    }

    @objc func screensChanged() {
        endZoom(animated: false)
        restorePosition()
        updatePreferredResolution()
    }

    /// yt-dlp was installed or updated: a YouTube window stuck on the fallback gets another try.
    @objc func ytdlpChanged() {
        // A paused window stays paused; it looks the stream up afresh when it is played again.
        guard panel.isVisible, isYouTube, player == nil, !isPaused else { return }
        // Only a window on the fallback, or with nothing to play, has something to gain.
        // One that is in the middle of looking its stream up is left to finish.
        guard youtubeMode == .embedded || youtubeMode == .page || idle else { return }
        reconnect()
    }

    // MARK: - Dragging

    func dragBegan(with modifiers: NSEvent.ModifierFlags = []) {
        dragStart = (NSEvent.mouseLocation, panel.frame.origin)
        dragMoved = false
        onlyMoving = !modifiers.isDisjoint(with: [.command, .option])
        // A new press is not the second half of a double-click that never came.
        pendingClick?.cancel()
        pendingClick = nil
        // One left over from a press whose release never arrived.
        zoomTimer?.cancel()
        zoomTimer = nil
        holdActive = false
        guard config.onHold != .none, !onlyMoving else { return }
        // A press that stays put this long is a hold, not the start of a click or a drag.
        let timer = DispatchWorkItem { [weak self] in self?.beginHold() }
        zoomTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: timer)
    }

    // MARK: - Holding for a closer look

    static let holdDelay: TimeInterval = 0.3
    static let zoomEnded = Notification.Name("PortholeZoomEnded")

    func enlarge(to cells: (columns: Int, rows: Int)) {
        guard let screen = currentScreen() else { return }
        let area = screen.widgetArea
        var size = spec.size(columns: cells.columns, rows: cells.rows)
        // A small screen shows as much as it has room for.
        size.width = min(size.width, area.width)
        size.height = min(size.height, area.height)
        // Grow away from the screen corner the window sits by, then stay on the screen.
        let position = StickyPosition(frame: panel.frame, area: area)
        var origin = position.origin(size: size, in: area)
        origin.x = max(area.minX, min(origin.x, area.maxX - size.width))
        origin.y = max(area.minY, min(origin.y, area.maxY - size.height))
        frameBeforeZoom = panel.frame
        // Over the other windows, this app's included.
        panel.level = .popUpMenu
        setFrame(CGRect(origin: origin, size: size), animated: true)
        updatePreferredResolution()
    }

    /// Puts the window back as it was. Returns true when it had been shown larger.
    @discardableResult
    func endZoom(animated: Bool = true) -> Bool {
        zoomTimer?.cancel()
        zoomTimer = nil
        zoomEnd?.cancel()
        zoomEnd = nil
        zoomStays = false
        guard let frame = frameBeforeZoom else { return false }
        frameBeforeZoom = nil
        setFrame(frame, animated: animated)
        // Windows that were under it and are still hidden get their ordinary check now.
        NotificationCenter.default.post(name: Self.zoomEnded, object: nil)
        applyLevel()
        updatePreferredResolution()
        return true
    }

    private func setFrame(_ frame: CGRect, animated: Bool) {
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            targetFrame = nil
            panel.setFrame(frame, display: true)
            return panel.invalidateShadow()
        }
        targetFrame = frame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            guard let self else { return }
            if self.targetFrame == frame { self.targetFrame = nil }
            self.panel.invalidateShadow()
        })
    }

    func dragContinued(with event: NSEvent) {
        // A window held for a closer look stays where it is.
        guard frameBeforeZoom == nil, let dragStart else { return }
        let mouse = NSEvent.mouseLocation
        let delta = CGPoint(x: mouse.x - dragStart.mouse.x, y: mouse.y - dragStart.mouse.y)
        // Ignore the tiny movement of an ordinary click.
        if !dragMoved, abs(delta.x) < 3, abs(delta.y) < 3 { return }
        dragMoved = true
        zoomTimer?.cancel()
        zoomTimer = nil

        var frame = panel.frame
        frame.origin = CGPoint(x: dragStart.origin.x + delta.x, y: dragStart.origin.y + delta.y)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? currentScreen() else { return }
        let area = screen.widgetArea

        // Holding Option moves freely.
        if settings.snapEnabled, !event.modifierFlags.contains(.option) {
            frame.origin = GridSnap.snap(frame: frame, area: area, spec: spec, threshold: Self.snapThreshold)
            overlay.show(on: screen, area: area, spec: spec,
                         corner: Corner.nearest(to: center, in: area), below: panel.level)
        } else {
            overlay.hide()
        }
        panel.setFrameOrigin(frame.origin)
    }

    /// Returns true when the mouse actually moved the window.
    @discardableResult
    func dragEnded() -> Bool {
        overlay.hide()
        dragStart = nil
        // Letting go of a held window is not a click. A hold that did not enlarge the window
        // may be followed by a drag, whose place is kept.
        let held = endHold()
        if dragMoved { savePosition() }
        return held || dragMoved || onlyMoving
    }

    // MARK: - Enlarged by a command or an event

    /// The size a command enlarges the window to when it names none.
    var commandZoom: HoldZoom { config.holdZoom == .off ? .large : config.holdZoom }

    /// Shows the window larger for a while, as holding the mouse on it does, or with no time
    /// given until `endZoom()`: by a command, or a click on the window.
    func zoom(to size: HoldZoom, for seconds: TimeInterval?) {
        guard panel.isVisible, let cells = size.cells else { return }
        guard let seconds else {
            // Held with the mouse: it goes back when let go.
            if frameBeforeZoom != nil, zoomEnd == nil { return }
            log(L("[%@] 放大到 %@", config.name, size.title))
            zoomEnd?.cancel()
            // Never run; it marks the window as enlarged by a command.
            zoomEnd = DispatchWorkItem {}
            if frameBeforeZoom == nil { enlarge(to: cells) }
            zoomStays = frameBeforeZoom != nil
            return
        }
        // Something that enlarges for a while does not shrink a window meant to stay large.
        if zoomStays { return }
        if frameBeforeZoom != nil {
            // Held with the mouse: it goes back when let go.
            guard zoomEnd != nil else { return }
            // Already enlarged by a command or an event: it stays, and goes back later.
            log(L("[%@] 繼續放大，%@ 秒後復原", config.name, Int(seconds)))
        } else {
            log(L("[%@] 放大到 %@，%@ 秒後復原", config.name, size.title, Int(seconds)))
            enlarge(to: cells)
        }
        zoomEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.endZoom() }
        zoomEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
    }
}
