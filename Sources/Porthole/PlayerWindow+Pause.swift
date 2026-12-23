import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

// Pausing: by the user, and by the app for windows that cannot be seen.

extension PlayerWindowController {
    // MARK: - Pause

    /// Whether there is something playing that can be paused: a camera, or YouTube by either method.
    var canPause: Bool {
        if userPaused || schedulePaused { return true }
        if player != nil || youtubeMode == .embedded { return true }
        if case .rtsp = current.source { return true }
        // A slideshow pauses on the picture it shows.
        return isSlideshow
    }

    /// Pauses, or plays again from the newest point of the stream. Played again by the person,
    /// rather than all at once, a window with its sound on becomes the one heard, and in a group
    /// where only one plays, the others pause.
    func togglePause(byUser: Bool = true) {
        let wasPaused = userPaused || schedulePaused
        defer {
            if wasPaused, !userPaused, !schedulePaused, byUser, wantsSound {
                SoundFocus.shared.take(self)
            } else {
                SoundFocus.shared.refresh()
            }
        }
        guard panel.isVisible, canPause else { return }
        // Before playing starts, as starting already works out who plays in the window's group.
        if wasPaused, byUser { SoundFocus.shared.started(self) }
        if schedulePaused, !userPaused {
            // Played by hand outside the times: it plays on until the next time they end.
            log(L("[%@] 播放時段外，手動繼續播放", config.name))
            schedulePaused = false
            playedOutsideTimes = true
            autoPaused = false
            resume()
            updatePauseButton()
            return
        }
        if userPaused {
            setUserPaused(false)
            autoPaused = false
            if schedulePaused {
                schedulePaused = false
                playedOutsideTimes = true
            }
            resume()
        } else {
            log(L("[%@] 暫停", config.name))
            setUserPaused(true)
            let wasPlaying = !autoPaused
            if wasPlaying { pausedAt = Date() }
            // Keep the picture, so the window has something to show if the app is restarted.
            // Taking it may take a frame or two; the stream stops once it is taken.
            let player = player
            savePoster { [weak self] picture in
                guard let self, self.userPaused else { return }
                if let picture, player != nil, self.player === player {
                    // Looking the stream up again after a long pause takes the player away;
                    // this keeps the picture on screen meanwhile.
                    self.videoView.setPoster(picture)
                }
                if wasPlaying, !self.autoPaused {
                    self.stopPlayback()
                }
            }
        }
        updatePauseButton()
    }

    /// Records the user's pause, so it survives a restart. A window that is no longer paused has no poster.
    func setUserPaused(_ paused: Bool) {
        userPaused = paused
        if config.paused != paused {
            settings.update(id) { $0.paused = paused }
        }
        if !paused {
            // The file is for a restart. The picture on screen stays as a background until
            // the stream is showing again; see `clearPoster`.
            Poster.remove(for: id)
        }
    }

    /// Takes the paused picture off the window, once there is a live one to show or nothing to wait for.
    func clearPoster() {
        if launchPosterShown {
            // The stream has its own picture now, or the window moved on to something else.
            launchPoster = nil
            launchPosterShown = false
            if !userPaused { Poster.remove(for: id) }
        }
        videoView.setPoster(nil)
    }

    /// Saves the picture now on screen, for the window to show after a restart, and hands
    /// it to `completion` on the main thread (nil when there is none to take).
    ///
    /// The system player gives out its pictures only to an output attached to it, and an
    /// attached output costs a conversion of every frame for as long as it stays: about a
    /// quarter of what a playing YouTube window costs. So it is attached just for this, and
    /// taken off again after the next frame, which usually takes a frame or two.
    func savePoster(completion: @escaping (CGImage?) -> Void = { _ in }) {
        let id = id
        if player == nil, case .rtsp = current.source {
            guard let buffer = stream.displayLayer.sampleBufferRenderer.displayedPixelBuffer() else {
                return completion(nil)
            }
            return Poster.save(buffer, for: id, completion: completion)
        }
        guard let player, let item = player.currentItem, item.status == .readyToPlay else { return completion(nil) }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        if player.rate == 0 {
            // Paused: nothing new is decoded unless asked. Going to the same spot asks for it.
            item.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        }
        let started = ProcessInfo.processInfo.systemUptime
        func poll() {
            let time = item.currentTime()
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                item.remove(output)
                return Poster.save(buffer, for: id, completion: completion)
            }
            guard ProcessInfo.processInfo.systemUptime - started < 0.8 else {
                item.remove(output)
                return completion(nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll)
        }
        poll()
    }

    /// Stops whatever is playing, keeping the last picture on screen.
    func stopPlayback() {
        if let player {
            // Fades out first when it can be heard; played again meanwhile, the pause is dropped.
            if player.isMuted || player.volume == 0 || player.rate == 0 {
                fader.cancel()
                player.pause()
            } else {
                let volume = player.volume
                fader.fade(player, to: 0, pausing: true) { [weak player] in
                    player?.pause()
                    player?.isMuted = true
                    player?.volume = volume
                }
            }
        } else if youtubeMode == .embedded {
            postToEmbeddedPlayer(#"[["pauseVideo",[]]]"#)
        } else if let webView {
            // A page: quieten whatever it plays. It is loaded afresh to play again.
            webView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(function(m){m.pause()})")
        } else {
            stream.pause()
        }
    }

    // MARK: Play times

    /// The window's play times ended or came round. What was playing pauses, and plays
    /// again when they come round; what the user paused stays paused.
    func setOutsidePlayTimes(_ outside: Bool) {
        defer { updatePauseButton() }
        // Played by hand outside the times: left alone until the times come round.
        if !outside { playedOutsideTimes = false }
        if outside, playedOutsideTimes { return }
        guard outside != schedulePaused else { return }
        if outside {
            schedulePaused = true
            guard panel.isVisible, !userPaused else { return }
            endZoom(animated: false)
            if autoPaused {
                // Already stopped for the screen; it now waits for the times as well.
                autoPaused = false
                return
            }
            log(L("[%@] 播放時段結束，暫停", config.name))
            pausedAt = Date()
            if player == nil, webView == nil, case .youtube = current.source {
                // Still being looked up: the answer is not to start anything when it comes.
                sourceGeneration += 1
            }
            savePoster { [weak self] _ in
                guard let self, self.schedulePaused, !self.userPaused else { return }
                self.stopPlayback()
            }
        } else {
            schedulePaused = false
            guard panel.isVisible, !userPaused else { return }
            if !darkReasons.isEmpty, shouldWaitForScreen(current.source) {
                // The screen is dark: it plays when the screen comes back.
                autoPaused = true
                return
            }
            log(L("[%@] 回到播放時段，繼續播放", config.name))
            resume()
        }
    }

    // MARK: Pausing while the screen cannot be seen

    enum DarkReason {
        case displayOff, locked, screenSaver, asleep
        /// Another user has the screen (fast user switching).
        case switchedOut

        var text: String {
            switch self {
            case .displayOff: L("螢幕關閉")
            case .locked: L("螢幕鎖定")
            case .screenSaver: L("螢幕保護程式")
            case .asleep: L("電腦睡眠")
            case .switchedOut: L("切換到別的使用者")
            }
        }
    }

    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")
    static let screenSaverStarted = Notification.Name("com.apple.screensaver.didstart")
    static let screenSaverStopped = Notification.Name("com.apple.screensaver.didstop")

    /// The reasons the screen cannot be seen at this moment, as far as can be asked. The
    /// notices only tell of changes; an app started while the screen is off would never hear.
    static func currentDarkReasons() -> Set<DarkReason> {
        var reasons: Set<DarkReason> = []
        // `--ignore-screen`: for testing while the screen is off.
        if TestHooks.flag("--ignore-screen") { return reasons }
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        if CGGetOnlineDisplayList(16, &displays, &count) == .success, count > 0,
           displays.prefix(Int(count)).allSatisfy({ CGDisplayIsAsleep($0) != 0 }) {
            reasons.insert(.displayOff)
        }
        if sessionIsLocked { reasons.insert(.locked) }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if let onConsole = session?["kCGSSessionOnConsoleKey"] as? Bool, !onConsole {
            reasons.insert(.switchedOut)
        }
        return reasons
    }

    /// Whether the login session says its screen is locked.
    private static var sessionIsLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private static func darkReason(for name: Notification.Name) -> DarkReason? {
        switch name {
        case NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification: .displayOff
        case NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification: .asleep
        case screenLocked, screenUnlocked: .locked
        case NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification: .switchedOut
        case screenSaverStarted, screenSaverStopped: .screenSaver
        default: nil
        }
    }

    /// Nobody can see the screen: every window without sound stops, whatever the setting for
    /// hidden windows says. One with its sound on plays on, to be listened to, until the Mac sleeps.
    @objc func screenWentDark(_ notification: Notification) {
        guard let reason = Self.darkReason(for: notification.name) else { return }
        darkReasons.insert(reason)
        cancelMouse()
        hideCheck?.cancel()
        guard panel.isVisible, !isPaused, !idle, shouldWaitForScreen(current.source) else { return }
        log(L("[%@] %@，暫停", config.name, reason.text))
        if player == nil, webView == nil, case .youtube = current.source {
            // Still being looked up: the answer is not to start anything when it comes.
            sourceGeneration += 1
        }
        autoPaused = true
        pausedAt = Date()
        stopPlayback()
    }

    /// Whether this source should hold off because the screen cannot be seen. A window with
    /// its sound on plays on, to be listened to, until the Mac itself sleeps.
    func shouldWaitForScreen(_ source: StreamSource) -> Bool {
        guard !darkReasons.isEmpty else { return false }
        switch source {
        case .empty, .invalid, .image: return false
        case .youtube: return darkReasons.contains(.asleep) || isSilent
        case .rtsp, .web: return true
        }
    }

    @objc func screenCameBack(_ notification: Notification) {
        guard let reason = Self.darkReason(for: notification.name) else { return }
        darkReasons.remove(reason)
        // The notices about locking and the screen saver are not ones macOS promises to send,
        // and the one that ends a state is sometimes left out (a Mac that sleeps during the
        // screen saver wakes straight to the lock screen). What can be told for sure clears the rest.
        switch reason {
        case .locked:
            // Unlocked: someone is looking at the desktop.
            darkReasons.removeAll()
        case .displayOff:
            // The screen saver does not outlast the screen going off.
            darkReasons.remove(.screenSaver)
        case .screenSaver, .asleep, .switchedOut:
            break
        }
        if darkReasons.contains(.locked), !Self.sessionIsLocked {
            darkReasons.remove(.locked)
        }
        // Waking a locked Mac shows the lock screen first: wait for the last reason to go.
        guard darkReasons.isEmpty, autoPaused else { return }
        // A window on another desktop stays paused, as it would have been anyway.
        if settings.pauseWhenHidden, !panel.occlusionState.contains(.visible), !isAudible { return }
        autoPaused = false
        guard !userPaused, !schedulePaused, panel.isVisible else { return }
        log(L("[%@] 螢幕回來了，繼續播放", config.name))
        resume()
        updatePauseButton()
    }

    // MARK: Pausing what cannot be seen

    /// Whether the window's sound is on: such a window keeps playing when it cannot be seen.
    var isAudible: Bool { hasSound && !isSilent }

    @objc func visibilityChanged() {
        hideCheck?.cancel()
        if panel.occlusionState.contains(.visible) {
            guard autoPaused, darkReasons.isEmpty else { return }
            autoPaused = false
            guard !userPaused, !schedulePaused, panel.isVisible else { return }
            log(L("[%@] 又看得到了，繼續播放", config.name))
            resume()
            updatePauseButton()
        } else {
            // Wait a moment: moving between desktops and Mission Control hide windows briefly.
            let check = DispatchWorkItem { [weak self] in self?.pauseIfHidden() }
            hideCheck = check
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: check)
        }
    }

    func pauseIfHidden() {
        defer { SoundFocus.shared.refresh() }
        // Being under a window that is only enlarged for a look does not count; one that stays
        // enlarged covers the others like any window.
        guard Self.enlargedWindows == Self.stayingEnlarged,
              settings.pauseWhenHidden, panel.isVisible, !panel.occlusionState.contains(.visible),
              !isPaused, !isAudible, player != nil || youtubeMode == .embedded || stream.status == .playing
        else { return }
        log(L("[%@] 看不到視窗（在別的桌面或被蓋住），暫停", config.name))
        autoPaused = true
        pausedAt = Date()
        stopPlayback()
    }

    /// Called when the sound is switched: a hidden window that fell silent is paused, one that became audible plays.
    func soundChangedWhileHidden() {
        guard !panel.occlusionState.contains(.visible) else { return }
        if autoPaused, isAudible, !userPaused, !schedulePaused {
            autoPaused = false
            resume()
        } else {
            pauseIfHidden()
        }
    }

    /// Plays again after a pause. A live stream may have ended meanwhile; every path here
    /// ends in the ordinary handling of that (`streamEnded`), so the next stream comes on
    /// just as if the end had been watched.
    func resume() {
        let name = config.name
        SoundFocus.shared.refresh()
        let pausedFor = -(pausedAt ?? Date()).timeIntervalSinceNow
        pausedAt = nil

        let paused: StreamRotation.Paused
        if player?.currentItem != nil {
            paused = nativeIsLive ? .broadcast : .video
        } else if case .rtsp = current.source {
            paused = .camera
        } else {
            paused = .unloaded
        }
        switch StreamRotation.resume(paused, pausedFor: pausedFor, trusted: Self.trustedPause) {
        case .reconnect:
            log(L("[%@] 繼續播放", name))
            videoView.showMessage(nil)
            return stream.start()
        case .carryOn:
            log(L("[%@] 繼續播放", name))
            clearPoster()
            if let player { playFadingIn(player) }
            return
        case .load:
            // Loading afresh starts a broadcast at its newest point. The address looked up before
            // is tried first, as it usually still works for hours; one that has stopped working,
            // for a broadcast that ended meanwhile, fails or hangs, and that looks it up again.
            log(paused == .broadcast ? L("[%@] 繼續播放，暫停了 %@ 秒，重新載入串流", name, Int(pausedFor)) : L("[%@] 繼續播放", name))
            return play(current.source)
        case .jumpToLive:
            break
        }
        guard let player, let item = player.currentItem else { return }
        clearPoster()
        // A short pause: jump to what is being broadcast now.
        player.seek(to: .positiveInfinity) { _ in
            DispatchQueue.main.async {
                guard let end = item.seekableTimeRanges.last?.timeRangeValue.end else { return }
                let behind = max(end.seconds - item.currentTime().seconds, 0)
                log(String(format: LFormat("[%@] 已跳到最新的位置（落後直播 %.0f 秒）"), name, behind))
            }
        }
        playFadingIn(player)
        // If nothing moves after that, the broadcast ended during the pause: look it up to find out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.player === player, player.currentItem === item, !self.isPaused,
                  player.timeControlStatus != .playing
            else { return }
            log(L("[%@] 繼續播放後沒有畫面，重新查詢串流", name))
            self.play(self.current.source)
        }
    }

    func updatePauseButton() {
        videoView.setPause(available: canPause, paused: userPaused || schedulePaused)
    }

    /// The embedded player takes commands as messages posted to its frame.
    func postToEmbeddedPlayer(_ commands: String) {
        webView?.evaluateJavaScript("""
        (function(){var f=document.querySelector('iframe');if(!f)return;
        \(commands).forEach(function(c){f.contentWindow.postMessage(JSON.stringify({event:'command',func:c[0],args:c[1]}),'https://www.youtube.com');});})()
        """)
    }
}
