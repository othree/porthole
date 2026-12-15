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
        case .floating:
            panel.level = .floating
        case .normal:
            panel.level = .normal
        case .desktop:
            // Desktop widgets sit two levels above the desktop icons.
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 2)
        }
        // On every desktop and above full-screen apps, staying put in Mission Control; or on one desktop only.
        panel.collectionBehavior = config.allDesktops
            ? [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            : [.managed, .ignoresCycle]
    }

    func applyFillMode() {
        let gravity: AVLayerVideoGravity = config.fillMode == .fill ? .resizeAspectFill : .resizeAspect
        stream.displayLayer.videoGravity = gravity
        playerLayer?.videoGravity = gravity
        // The YouTube page bakes the fill mode into its layout.
        if webView != nil, panel.isVisible {
            startSource()
        }
        updatePreferredResolution()
    }

    /// Resizes to the current widget size, keeping the window by the same screen corner.
    func applySize() {
        let size = spec.size(config.widgetSize)
        let screen = currentScreen()
        let position = StickyPosition(frame: panel.frame, area: screen.widgetArea)
        let origin = position.origin(size: size, in: screen.widgetArea)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
        savePosition()
        updatePreferredResolution()
    }

    // MARK: - Position

    func currentScreen() -> NSScreen {
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? panel.screen ?? NSScreen.main ?? NSScreen.screens[0]
    }

    func savePosition() {
        let screen = currentScreen()
        let position = StickyPosition(frame: panel.frame, area: screen.widgetArea)
        settings.update(id) {
            $0.positions[screen.stableID] = position
            $0.lastScreenID = screen.stableID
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
            savePosition()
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
                guard area.maxY - frame.maxY == position.dy, area.maxX - frame.maxX == position.dx else { continue }
                if !taken.contains(where: { $0.intersects(frame) }) {
                    return position
                }
            }
        }
        return StickyPosition(corner: .topRight, dx: edge, dy: edge)
    }

    @objc func screensChanged() {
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

    @objc func displayWentToSleep() {
        stream.pause()
        player?.pause()
    }

    @objc func displayWokeUp() {
        // What the user paused stays paused.
        guard panel.isVisible, !isPaused else { return }
        stream.resumeIfPaused()
        if player != nil {
            // A live stream is far behind after a sleep; start over at the live edge.
            startSource()
        }
    }


    // MARK: - Dragging

    func dragBegan() {
        dragStart = (NSEvent.mouseLocation, panel.frame.origin)
        dragMoved = false
    }

    func dragContinued(with event: NSEvent) {
        guard let dragStart else { return }
        let mouse = NSEvent.mouseLocation
        let delta = CGPoint(x: mouse.x - dragStart.mouse.x, y: mouse.y - dragStart.mouse.y)
        // Ignore the tiny movement of an ordinary click.
        if !dragMoved, abs(delta.x) < 3, abs(delta.y) < 3 { return }
        dragMoved = true

        var frame = panel.frame
        frame.origin = CGPoint(x: dragStart.origin.x + delta.x, y: dragStart.origin.y + delta.y)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? currentScreen()
        let area = screen.widgetArea

        // Holding Command moves freely.
        if settings.snapEnabled, !event.modifierFlags.contains(.command) {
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
        guard dragMoved else { return false }
        savePosition()
        return true
    }
}
