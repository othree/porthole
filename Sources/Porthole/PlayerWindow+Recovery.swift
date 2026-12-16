import AVFoundation
import AppKit
import Network
import WebKit

/// Whether the Mac has a network connection, and notice of it coming back.
final class NetworkWatch {
    static let shared = NetworkWatch()
    /// Posted on the main thread when the connection comes back after being lost.
    static let cameBack = Notification.Name("PortholeNetworkCameBack")

    private let monitor = NWPathMonitor()
    /// Assumed until the first report, which comes at once.
    private(set) var isOnline = true
    /// PORTHOLE_OFFLINE=from,to pretends there is no network between those seconds, for testing.
    private var pretendOffline = false

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.update(path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "porthole.network"))
        if let times = TestHooks.value("PORTHOLE_OFFLINE")?.split(separator: ",").compactMap({ Double($0) }), times.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + times[0]) { [self] in
                pretendOffline = true
                update(false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + times[1]) { [self] in
                pretendOffline = false
                update(monitor.currentPath.status == .satisfied)
            }
        }
    }

    private func update(_ online: Bool) {
        let online = online && !pretendOffline
        guard online != isOnline else { return }
        isOnline = online
        log(online ? "網路恢復" : "網路中斷")
        if online {
            NotificationCenter.default.post(name: Self.cameBack, object: nil)
        }
    }
}

// Getting back to playing after something went wrong that may pass: the network, a stream
// that stalls, a web page that failed or whose process ended.

extension PlayerWindowController {
    /// How long the system player may wait for data before the stream is looked up again.
    static let stallLimit: TimeInterval = 25
    /// How long a window stays on YouTube's embedded player before the system player is tried again.
    static let fallbackRetry: TimeInterval = 15 * 60

    /// Whether the window is short of what it should show, for a reason that may have passed.
    var needsRecovery: Bool {
        guard panel.isVisible, !isPaused, darkReasons.isEmpty else { return false }
        if waitingForNetwork || webLoadFailed || idle { return true }
        if case .retrying = stream.status { return true }
        if isYouTube, youtubeMode == .embedded || youtubeMode == .page, YTDLP.shared.locate() != nil { return true }
        if let player, player.timeControlStatus != .playing { return true }
        return false
    }

    @objc func networkCameBack() {
        guard needsRecovery else { return }
        log("[\(config.name)] 網路恢復，重新連線")
        reconnect()
    }

    /// Shows that the window waits for the network, instead of giving up on what it plays.
    func waitForNetwork() {
        waitingForNetwork = true
        stopNative()
        videoView.setWebView(nil)
        webView = nil
        videoView.showMessage("等待網路連線…")
        log("[\(config.name)] 沒有網路，等網路恢復")
    }

    // MARK: The system player

    /// Watches a playing stream for being stuck: waiting for data that does not come,
    /// which the system player can do for ever without calling it a failure.
    func watchForStall(_ player: AVPlayer) {
        stallTimer?.invalidate()
        stalledSince = nil
        stallTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self, weak player] _ in
            guard let self, let player, self.player === player else { return }
            guard player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                  !self.isPaused, self.darkReasons.isEmpty, self.panel.isVisible
            else {
                self.stalledSince = nil
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let since = self.stalledSince ?? now
            self.stalledSince = since
            guard now - since >= Self.stallLimit else { return }
            self.stalledSince = nil
            guard NetworkWatch.shared.isOnline else { return self.waitForNetwork() }
            log("[\(self.config.name)] 播放卡住 \(Int(Self.stallLimit)) 秒，重新查詢串流")
            self.forgetRememberedStream()
            self.play(self.current.source)
        }
    }

    func stopWatchingForStall() {
        stallTimer?.invalidate()
        stallTimer = nil
        stalledSince = nil
    }

    /// A window that fell back on the embedded player tries the system player again now and then:
    /// what failed may have been passing, and the system player is lighter and fits the window.
    func retryNativeIfLongOnFallback() {
        guard let since = fallbackSince, ProcessInfo.processInfo.systemUptime - since >= Self.fallbackRetry,
              panel.isVisible, !isPaused, darkReasons.isEmpty, isYouTube,
              youtubeMode == .embedded || youtubeMode == .page, YTDLP.shared.locate() != nil
        else { return }
        log("[\(config.name)] 已用內嵌播放器 \(Int(Self.fallbackRetry / 60)) 分鐘，再試一次系統播放器")
        nativeFailures = 0
        reconnect()
    }

    // MARK: Web pages

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webPageFailed(webView, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webPageFailed(webView, error)
    }

    private func webPageFailed(_ view: WKWebView, _ error: Error) {
        let error = error as NSError
        // Leaving a page before it finished is not a failure.
        guard self.webView === view, !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled),
              !(error.domain == "WebKitErrorDomain" && error.code == 102) else { return }
        webLoadFailed = true
        // A page that keeps failing is tried less and less often, up to every ten minutes.
        let delay = webRetryDelay
        webRetryDelay = min(webRetryDelay * 2, 600)
        log("[\(config.name)] 網頁載入失敗：\(error.localizedDescription)。\(Int(delay)) 秒後重試")
        retryWebLater(view, after: delay)
    }

    /// The page's process ended, from a crash or from the system reclaiming memory, leaving the window blank.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        webLoadFailed = true
        log("[\(config.name)] 網頁的行程結束了，重新載入")
        retryWebLater(webView, after: 2)
    }

    private func retryWebLater(_ view: WKWebView, after delay: TimeInterval) {
        webRetry?.cancel()
        let retry = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, self.webView === view, self.webLoadFailed,
                  self.panel.isVisible, !self.isPaused, self.darkReasons.isEmpty else { return }
            // Without a network, the network's return does it.
            guard NetworkWatch.shared.isOnline else { return }
            // Not `reconnect()`, which would start the growing wait over.
            self.startSource()
        }
        webRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
    }
}
