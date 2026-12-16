import AVFoundation
import AppKit
import Network
import WebKit

/// Whether the Mac has a network connection, and notice of it coming back.
final class NetworkWatch {
    static let shared = NetworkWatch()
    /// Posted on the main thread when the connection comes back after being lost.
    static let cameBack = Notification.Name("PortholeNetworkCameBack")
    /// Posted on the main thread when the Mac stays online but by another way: another Wi-Fi, a hotspot, a VPN.
    /// Connections made the old way may be dead without saying so.
    static let changed = Notification.Name("PortholeNetworkChanged")

    private let monitor = NWPathMonitor()
    /// Assumed until the first report, which comes at once.
    private(set) var isOnline = true
    /// PORTHOLE_OFFLINE=from,to pretends there is no network between those seconds, for testing.
    private var pretendOffline = false
    /// The way out last seen while online: the interface, its addresses and the gateways.
    private var route: String?
    private var announceChange: DispatchWorkItem?
    /// When the way out last changed, so a stream that stalls just after is looked into sooner.
    private(set) var changedAt: TimeInterval = -.infinity

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let route = path.status == .satisfied ? Self.route(of: path) : nil
            DispatchQueue.main.async {
                self?.update(path.status == .satisfied)
                self?.noteRoute(route)
            }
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
        // PORTHOLE_NETCHANGE=seconds pretends the network changed then, for testing.
        if let seconds = TestHooks.value("PORTHOLE_NETCHANGE").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in announce(L("（測試）")) }
        }
    }

    /// Notices a different way out. Reports come in bursts while a network is joined, so it waits for them to settle.
    private func noteRoute(_ new: String?) {
        guard let new else { return }  // Going offline is told by `update`; the route is compared when back.
        defer { route = new }
        guard let old = route, old != new else { return }
        announceChange?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.announce("") }
        announceChange = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func announce(_ note: String) {
        changedAt = ProcessInfo.processInfo.systemUptime
        log(L("網路換了%@，重新連線", note))
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// The interface used, its addresses and the gateways: what changes when the Mac joins another network.
    private static func route(of path: NWPath) -> String {
        guard let interface = path.availableInterfaces.first?.name else { return "" }
        var addresses: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            var item = list
            while let entry = item?.pointee {
                defer { item = entry.ifa_next }
                guard String(cString: entry.ifa_name) == interface, let address = entry.ifa_addr,
                      [UInt8(AF_INET), UInt8(AF_INET6)].contains(address.pointee.sa_family) else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let text = String(cString: host)
                    // Temporary IPv6 addresses come and go on their own.
                    if !text.hasPrefix("fe80"), address.pointee.sa_family == UInt8(AF_INET) { addresses.append(text) }
                }
            }
            freeifaddrs(list)
        }
        let gateways = path.gateways.map { "\($0)" }
        return ([interface] + addresses.sorted() + gateways.sorted()).joined(separator: " ")
    }

    private func update(_ online: Bool) {
        let online = online && !pretendOffline
        guard online != isOnline else { return }
        isOnline = online
        log(online ? L("網路恢復") : L("網路中斷"))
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

    /// Another Wi-Fi, a hotspot or a VPN: a camera's connection was made the old way and may be dead
    /// without saying so, so it is made again. The system player fetches each piece afresh, so a playing
    /// YouTube stream is left alone; if it does stall, that is looked into sooner than usual.
    @objc func networkChanged() {
        guard panel.isVisible, !isPaused, darkReasons.isEmpty else { return }
        if case .rtsp = current.source, player == nil {
            log(L("[%@] 網路換了，重新連線攝影機", config.name))
            reconnect()
        } else if needsRecovery, player?.timeControlStatus != .waitingToPlayAtSpecifiedRate {
            log(L("[%@] 網路換了，重新連線", config.name))
            reconnect()
        }
    }

    @objc func networkCameBack() {
        guard needsRecovery else { return }
        log(L("[%@] 網路恢復，重新連線", config.name))
        reconnect()
    }

    /// Shows that the window waits for the network, instead of giving up on what it plays.
    func waitForNetwork() {
        waitingForNetwork = true
        stopNative()
        videoView.setWebView(nil)
        webView = nil
        videoView.showMessage(L("等待網路連線…"))
        log(L("[%@] 沒有網路，等網路恢復", config.name))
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
            // Just after the network changed, a stall is most likely the old way being dead.
            let limit = now - NetworkWatch.shared.changedAt < 60 ? 10 : Self.stallLimit
            guard now - since >= limit else { return }
            self.stalledSince = nil
            guard NetworkWatch.shared.isOnline else { return self.waitForNetwork() }
            log(L("[%@] 播放卡住 %@ 秒，重新查詢串流", self.config.name, Int(limit)))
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
        log(L("[%@] 已用內嵌播放器 %@ 分鐘，再試一次系統播放器", config.name, Int(Self.fallbackRetry / 60)))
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
        log(L("[%@] 網頁載入失敗：%@。%@ 秒後重試", config.name, error.localizedDescription, Int(delay)))
        retryWebLater(view, after: delay)
    }

    /// The page's process ended, from a crash or from the system reclaiming memory, leaving the window blank.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        webLoadFailed = true
        log(L("[%@] 網頁的行程結束了，重新載入", config.name))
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
