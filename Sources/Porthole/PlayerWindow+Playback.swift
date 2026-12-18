import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

// Playing one source: a camera, YouTube in the system player, or a web view.

extension PlayerWindowController {
    // MARK: One source

    /// Plays one source: a camera stream, a YouTube video or a web page.
    func play(_ source: StreamSource) {
        sourceGeneration += 1
        let generation = sourceGeneration
        let name = config.name
        stopNative()
        if case .image = source, stillImage != nil {
            // From one picture to the next the view stays, so the change can fade.
            imageTimer?.invalidate()
            imageStamp = nil
            imageLoadedAt = nil
        } else {
            stopImage()
        }
        current.source = source
        waitingForNetwork = false
        webLoadFailed = false
        fallbackSince = nil
        idle = false
        autoPaused = false
        defer { updatePauseButton() }
        if !startPaused, schedulePaused {
            // A list moved on, or a lookup came back, outside the play times.
            stream.pause()
            pausedAt = Date()
            return
        }
        if !startPaused, shouldWaitForScreen(source) {
            // A list moved on, or a lookup came back, while nobody can see the screen.
            log(L("[%@] 螢幕看不到，等螢幕回來再播", name))
            stream.pause()
            autoPaused = true
            pausedAt = Date()
            return
        }
        if startPaused {
            // Paused when the app last quit: show the saved picture and wait for the play button.
            startPaused = false
            launchPosterLoaded = true
            userPaused = true
            pausedAt = .distantPast
            stream.stop()
            videoView.setWebView(nil)
            webView = nil
            youtubeMode = nil
            let poster = Poster.load(for: id)
            videoView.setPoster(poster)
            videoView.showMessage(poster == nil ? L("已暫停") : nil)
            log(L("[%@] 上次是暫停的，維持暫停", name))
            return
        }
        setUserPaused(false)
        if let launchPoster, source != .empty, source != .invalid {
            // The picture from the last run is put back on every attempt until the stream
            // has one of its own: looking a stream up may take more than one.
            videoView.setPoster(launchPoster)
            launchPosterShown = true
        }

        switch source {
        case .youtube(let embed, let page):
            let hasTool = YTDLP.shared.locate() != nil
            // With other streams to turn to, one that keeps failing is skipped.
            if inPlaylist, hasTool, nativeFailures >= 2 {
                log(L("[%@] 播放連續失敗，換下一個", name))
                return advance()
            }
            // Native playback needs yt-dlp. Without it, or after it failed twice in a row, use the embedded player.
            guard hasTool, nativeFailures < 2 else {
                // No yt-dlp yet: fetch it in the background. The window switches over when it arrives.
                YTDLP.shared.installIfMissing()
                return showYouTubeWeb(embed, page: page)
            }
            stream.stop()
            videoView.setWebView(nil)
            webView = nil
            if !NetworkWatch.shared.isOnline {
                // Asking now could only fail, and a failure here means the fallback.
                return waitForNetwork()
            }
            if let kept = YTDLP.shared.rememberedStream(for: page) {
                // Looked up not long ago: play that, and look it up again only if it fails.
                log(L("[%@] 用上次查到的串流，不重新查詢", name))
                rememberedPage = page
                playNative(kept.url, live: kept.liveStatus == "is_live")
                // An address that has gone bad may also just hang.
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                    guard let self, generation == self.sourceGeneration, self.rememberedPage == page else { return }
                    self.nativeFailed(L("沒有回應"))
                }
                return
            }
            rememberedPage = nil
            videoView.showMessage(L("正在取得 YouTube 串流…"))
            log(L("[%@] 用 yt-dlp 查詢 YouTube 串流", name))
            YTDLP.shared.streamURL(for: page) { [weak self] result in
                guard let self, generation == self.sourceGeneration, self.panel.isVisible else { return }
                switch result {
                case .success(let found):
                    // In a list, a broadcast that is over is skipped instead of replaying its recording.
                    if self.inPlaylist, found.isOffAir {
                        log(L("[%@] 這個直播已經結束或尚未開始", name))
                        self.nativeIsLive = true
                        self.streamEnded()
                    } else {
                        self.playNative(found.url, live: found.liveStatus == "is_live")
                    }
                case .failure(let error):
                    log("[\(name)] \(error.localizedDescription)")
                    if !NetworkWatch.shared.isOnline {
                        // The network went while asking: nothing wrong with the stream.
                        self.waitForNetwork()
                    } else if self.inPlaylist {
                        self.advance()
                    } else {
                        self.showYouTubeWeb(embed, page: page)
                    }
                }
            }
        case .web(let url):
            showWebAddress(url)
        case .image(let url):
            showImage(url)
        case .invalid:
            log(L("[%@] 網址格式不正確", name))
            fallthrough
        case .rtsp, .empty:
            youtubeMode = nil
            videoView.setSoundAvailable(false)
            videoView.showMessage(nil)
            videoView.setWebView(nil)
            webView = nil
            stream.start()
        }
    }

    // MARK: YouTube, played by the system player

    func playNative(_ url: URL, live: Bool) {
        let name = config.name
        log(L("[%@] 取得串流（%@），用系統播放器播放", name, url.host ?? ""))
        let item = AVPlayerItem(url: url)
        item.preferredMaximumResolution = preferredResolution()
        let player = AVPlayer(playerItem: item)
        player.volume = Float(config.volume)
        // Silent until it first plays, and fading in then, rather than starting abruptly.
        player.isMuted = true
        fader.cancel()
        firstPlayObservation = player.observe(\.timeControlStatus) { [weak self, weak player] _, _ in
            DispatchQueue.main.async {
                guard let self, let player, self.player === player,
                      self.firstPlayObservation != nil, player.timeControlStatus == .playing
                else { return }
                self.firstPlayObservation = nil
                self.applyVolume()
            }
        }
        nativeIsLive = live
        watchForStall(player)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = config.fillMode == .fill ? .resizeAspectFill : .resizeAspect
        self.player = player
        playerLayer = layer
        youtubeMode = .native
        videoView.showMessage(nil)
        videoView.setPlayerLayer(layer)
        applyVolume()
        updatePauseButton()

        itemObservation = item.observe(\.status) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, self.player?.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    let size = item.presentationSize
                    log(L("[%@] 開始播放 %@×%@", name, Int(size.width), Int(size.height)))
                    // Now it has sound: it may be the one to hear.
                    SoundFocus.shared.refresh()
                    self.nativeFailures = 0
                    self.skipped = 0
                    // It plays: from here on a failure is the stream's own.
                    self.rememberedPage = nil
                    self.clearPoster()
                case .failed:
                    self.nativeFailed(item.error?.localizedDescription ?? L("未知錯誤"))
                default:
                    break
                }
            }
        }
        // The stream URL expires after some hours; playback then fails and a new one is looked up.
        failureObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self?.nativeFailed(error?.localizedDescription ?? L("播放中斷"))
        }
        // A live stream that ends, or a video that reaches its end.
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            guard let self, self.player?.currentItem === item else { return }
            self.streamEnded()
        }
        player.play()
    }

    /// The most detail the window can show: the smallest of YouTube's usual resolutions that
    /// still covers the window's pixels. Anything above it costs bandwidth and decoding for nothing.
    func preferredResolution() -> CGSize {
        let needed = neededPictureHeight()
        let rung = [144, 240, 360, 480, 720, 1080].first { CGFloat($0) >= needed } ?? 1080
        return CGSize(width: CGFloat(rung) * 16 / 9, height: CGFloat(rung))
    }

    /// Pixel rows of a 16:9 picture that the window shows, at the size it has or is growing to.
    func neededPictureHeight() -> CGFloat {
        let scale = (panel.screen ?? currentScreen())?.backingScaleFactor ?? 2
        let frame = targetFrame ?? panel.frame
        let width = frame.width * scale
        let height = frame.height * scale
        // A 16:9 picture that fills the window is as tall as the window or as wide, whichever asks more;
        // one that fits inside needs less.
        return config.fillMode == .fill ? max(height, width * 9 / 16) : min(height, width * 9 / 16)
    }

    /// Call when the window's size, screen or fill mode changed.
    func updatePreferredResolution() {
        // A camera with several addresses changes to the one that suits the new size.
        stream.setDetailStep(config.cameraDetail.step)
        stream.setNeededHeight(Int(neededPictureHeight()))
        guard let item = player?.currentItem else { return }
        let size = preferredResolution()
        if item.preferredMaximumResolution != size {
            item.preferredMaximumResolution = size
            log(L("[%@] 視窗大小改變，解析度上限改為 %@p", config.name, Int(size.height)))
        }
    }

    // MARK: Stream info

    /// Shows or hides the line of stream details in the window's corner, following the setting.
    func applyShowInfo() {
        infoTimer?.invalidate()
        infoTimer = nil
        guard config.showInfo, panel.isVisible else {
            return videoView.showInfo(nil)
        }
        videoView.showInfo(infoText())
        // A paused window has nothing new to report: the line is written once and left.
        guard !isPaused else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.videoView.showInfo(self.infoText())
        }
        timer.tolerance = 0.4
        infoTimer = timer
    }

    /// The summary without the window's name, which the window does not need to be told.
    func infoText() -> String {
        var text = summary()
        // Small windows have little room: drop what the picture already says.
        for prefix in [L("%@：", config.name), L("YouTube（系統播放器）· "), L("播放中 · ")] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        return text
    }

    /// The one place that acts on the end of the current stream, however the end was noticed:
    /// the player reached it, yt-dlp reported the broadcast over, or playback could not be
    /// picked up again after a pause. What to do is decided by `StreamRotation.afterEnd`.
    func streamEnded() {
        let name = config.name
        let isVideo = player != nil && !nativeIsLive
        switch StreamRotation.afterEnd(choices: choices.count, isVideo: isVideo, inPlaylist: inPlaylist) {
        case .next:
            log(L("[%@] 播放結束，換下一個", name))
            advance()
        case .replay:
            log(L("[%@] 播放結束，從頭重播", name))
            player?.seek(to: .zero)
            player?.play()
        case .lookAgain:
            log(L("[%@] 直播結束，重新看清單", name))
            advance()
        case .nothing:
            log(L("[%@] 直播結束", name))
        }
    }

    /// Makes the next start look the current YouTube stream up afresh.
    func forgetRememberedStream() {
        rememberedPage = nil
        if case .youtube(_, let page) = current.source {
            YTDLP.shared.forgetStream(for: page)
        }
    }

    func nativeFailed(_ message: String) {
        guard player != nil else { return }
        if let page = rememberedPage {
            // The remembered address no longer works. That is no fault of the stream's.
            rememberedPage = nil
            YTDLP.shared.forgetStream(for: page)
            log(L("[%@] 上次查到的串流不能用了（%@），重新查詢", config.name, message))
            return play(current.source)
        }
        nativeFailures += 1
        log(L("[%@] 系統播放器失敗：%@。重新查詢串流", config.name, message))
        play(current.source)
    }

    func stopNative() {
        stopWatchingForStall()
        itemObservation?.invalidate()
        itemObservation = nil
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        failureObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        firstPlayObservation = nil
        fader.cancel()
        player?.pause()
        player = nil
        playerLayer = nil
        videoView.setPlayerLayer(nil)
        videoView.setSoundAvailable(false)
    }

    // MARK: YouTube and web pages, shown in a web view

    /// The fallback when yt-dlp is missing or failed: YouTube's embedded player, or for a
    /// page that cannot be embedded, the page itself.
    func showYouTubeWeb(_ embed: URL?, page: URL) {
        videoView.showMessage(nil)
        fallbackSince = ProcessInfo.processInfo.systemUptime
        guard let embed else {
            log(L("[%@] 這個網址無法內嵌，直接顯示 YouTube 頁面", config.name))
            youtubeMode = .page
            showWeb().load(URLRequest(url: page))
            return
        }
        log(L("[%@] 用 YouTube 內嵌播放器播放", config.name))
        youtubeMode = .embedded
        SoundFocus.shared.refresh()
        applyVolume()
        showWeb().loadHTMLString(
            Self.youtubePage(embed: embed, fill: config.fillMode == .fill),
            // YouTube refuses to play in a page that does not identify itself with a web address.
            baseURL: URL(string: "https://porthole.local/")
        )
    }

    func showWebPage(_ url: URL) {
        log(L("[%@] 顯示網頁 %@", config.name, url.host ?? ""))
        youtubeMode = nil
        videoView.setSoundAvailable(false)
        showWeb().load(URLRequest(url: url))
    }

    func showWeb() -> WKWebView {
        stream.stop()
        clearPoster()
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        // Start playing without a click; the window does not pass clicks to the page.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: videoView.bounds, configuration: configuration)
        view.underPageBackgroundColor = .black
        view.navigationDelegate = self
        webView = view
        videoView.setWebView(view)
        return view
    }

    // The embedded player ignores commands until it has loaded, and gives no simple signal
    // for that, so the volume is sent a few times after the page finishes loading.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if self.webView === webView {
            webLoadFailed = false
            webRetryDelay = 30
        }
        for delay in [1.0, 3.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                guard let self, let webView, self.webView === webView else { return }
                self.applyVolume()
            }
        }
    }

    /// A page holding only the YouTube player. With `fill` the 16:9 player covers the
    /// window and is cropped, like the camera view; otherwise it fits inside.
    static func youtubePage(embed: URL, fill: Bool) -> String {
        let size = fill
            ? "width:max(100vw,177.78vh);height:max(100vh,56.25vw)"
            : "width:100vw;height:100vh"
        return """
        <!doctype html><html><head><meta charset="utf-8"><style>
        html,body{margin:0;height:100%;background:#000;overflow:hidden}
        iframe{position:absolute;top:50%;left:50%;transform:translate(-50%,-50%);border:0;\(size)}
        </style></head><body>
        <iframe src="\(embed.absoluteString)" allow="autoplay; encrypted-media; picture-in-picture"
          referrerpolicy="strict-origin-when-cross-origin"></iframe>
        </body></html>
        """
    }
}
