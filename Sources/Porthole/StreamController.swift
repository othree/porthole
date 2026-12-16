import AVFoundation
import Foundation
import RTSPKit
import StreamSource

/// Counts frames and bytes between two readings. Written from the stream queue, read from the main thread.
final class StreamStats: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var bytes = 0
    private var since = Date()
    private var total: Int64 = 0
    private var latest: (fps: Double, mbps: Double) = (0, 0)
    /// How long a measurement runs before it replaces the previous one.
    private static let window: TimeInterval = 2

    func count(bytes count: Int) {
        lock.lock()
        frames += 1
        bytes += count
        total += Int64(count)
        lock.unlock()
    }

    /// Every byte counted so far.
    var totalBytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return total
    }

    /// Frames per second and megabits per second over the last couple of seconds.
    /// Any number of readers may ask, as often as they like: all get the same figures.
    func rates(now: Date = Date()) -> (fps: Double, mbps: Double) {
        lock.lock()
        defer { lock.unlock() }
        let seconds = now.timeIntervalSince(since)
        if seconds >= Self.window {
            latest = (Double(frames) / seconds, Double(bytes) * 8 / seconds / 1_000_000)
            frames = 0
            bytes = 0
            since = now
        }
        return latest
    }

    /// Starts measuring afresh, for a new connection.
    func reset() {
        lock.lock()
        frames = 0
        bytes = 0
        since = Date()
        latest = (0, 0)
        lock.unlock()
    }
}

/// Hands pictures to the display layer from one connection at a time. Connections deliver
/// on their own queues; this decides, under a lock, whose pictures are shown.
final class Feed: @unchecked Sendable {
    enum Result {
        case shown
        /// Shown, and this connection has just taken over from another.
        case tookOver
        case dropped
        /// The decoder gave up; it can only restart from a keyframe. `tookOver`: this
        /// connection has just taken over all the same.
        case needsKeyframe(String, tookOver: Bool)
    }

    private let lock = NSLock()
    private let renderer: AVSampleBufferVideoRenderer
    private var ownership = FeedOwnership()

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    /// Whose pictures are shown from now on. Zero: nobody's.
    func setOwner(_ id: Int, flush: Bool) {
        lock.lock()
        ownership.setOwner(id)
        if flush { renderer.flush() }
        lock.unlock()
    }

    /// Lets this connection replace the one being shown, starting with its first picture,
    /// which is always a keyframe.
    func setCandidate(_ id: Int) {
        lock.lock()
        ownership.setCandidate(id)
        lock.unlock()
    }

    /// Takes that permission back. False when the connection has taken over already.
    func withdraw(_ id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ownership.withdraw(id)
    }

    func enqueue(_ buffer: CMSampleBuffer, from id: Int) -> Result {
        lock.lock()
        defer { lock.unlock() }
        var result = Result.shown
        switch ownership.admit(id) {
        case .drop:
            return .dropped
        case .takeOver:
            renderer.flush()
            result = .tookOver
        case .show:
            break
        }
        if renderer.status == .failed {
            let reason = renderer.error?.localizedDescription ?? L("未知錯誤")
            renderer.flush()
            if case .tookOver = result { return .needsKeyframe(reason, tookOver: true) }
            return .needsKeyframe(reason, tookOver: false)
        }
        renderer.enqueue(buffer)
        return result
    }
}

/// Owns one window's connection to its camera: plays the URL into `displayLayer`
/// and reconnects with a growing delay when the stream drops.
///
/// A camera may have several addresses, one per resolution. The controller then plays the
/// one that suits the size the window shows, and changes over without a gap when that
/// size changes: the new connection is started beside the old one and takes its place
/// with its first picture.
final class StreamController {
    enum Status: Equatable {
        case needsSetup
        case connecting
        case playing
        case paused
        /// The last attempt failed; another one is scheduled.
        case retrying(String)
    }

    let displayLayer = AVSampleBufferDisplayLayer()
    let stats = StreamStats()
    var onStatus: ((Status) -> Void)?
    private(set) var status: Status = .needsSetup
    private(set) var videoInfo: VideoInfo?

    /// The window's name, used to tell streams apart in the log.
    private let name: () -> String
    /// The camera's addresses; empty when the window has none.
    private let urls: () -> [URL]
    private let feed: Feed

    private struct Connection {
        var client: RTSPClient
        var url: URL
        var id: Int
        var info: VideoInfo?
    }

    /// The connection whose pictures are shown.
    private var showing: Connection?
    /// A connection in another resolution, on its way to replace `showing`.
    private var replacement: Connection?
    /// A short connection that only finds out an address's resolution.
    private var probe: Connection?
    /// Every connection gets a number; results from one that is no longer current are ignored.
    private var lastID = 0
    /// The number of the attempt whose pictures are to be shown.
    private var showingID = 0
    private var retryDelay: TimeInterval = 1
    private var wantsPlayback = false
    /// Pixel rows of picture the window shows.
    private var neededHeight = 360
    /// Sizes above the one that covers the window, as the window's setting asks.
    private var detailStep = 0
    /// Addresses that failed lately, passed over for a while when another one works. The
    /// value is the time, on the uptime clock, until which each is left alone.
    private var avoidedUntil: [URL: TimeInterval] = [:]
    private static let avoidFor: TimeInterval = 120

    /// The addresses being passed over right now.
    private var avoided: Set<URL> {
        let now = ProcessInfo.processInfo.systemUptime
        avoidedUntil = avoidedUntil.filter { $0.value > now }
        return Set(avoidedUntil.keys)
    }

    private func avoid(_ url: URL) {
        avoidedUntil[url] = ProcessInfo.processInfo.systemUptime + Self.avoidFor
    }
    /// Picture heights found for addresses, by `Self.key(for:)`.
    private var heights = Preferences.cameraHeights

    init(name: @escaping () -> String, urls: @escaping () -> [URL]) {
        self.name = name
        self.urls = urls
        feed = Feed(renderer: displayLayer.sampleBufferRenderer)
    }

    private func note(_ message: String) {
        log("[\(name())] \(message)")
    }

    private func newID() -> Int {
        lastID += 1
        return lastID
    }

    /// Starts playing, or restarts with the current URL.
    func start() {
        wantsPlayback = true
        retryDelay = 1
        avoidedUntil = [:]
        connect()
    }

    /// Stops playing and forgets the stream, when the window switches to another kind of source.
    func stop() {
        wantsPlayback = false
        dropConnections()
        videoInfo = nil
        setStatus(.needsSetup)
    }

    /// Stops playing until `start()` is called, for example while the screen is asleep.
    func pause() {
        guard wantsPlayback else { return }
        wantsPlayback = false
        dropConnections()
        note(L("暫停串流"))
        setStatus(.paused)
    }

    func resumeIfPaused() {
        if status == .paused {
            start()
        }
    }

    /// Lets go of every connection. Stopping one takes a moment on its own queue, and a
    /// picture may still arrive meanwhile; the feed no longer takes it.
    private func dropConnections() {
        showingID = newID()
        feed.setOwner(0, flush: false)
        for connection in [showing, replacement, probe] {
            connection?.client.stop()
        }
        showing = nil
        replacement = nil
        probe = nil
    }

    // MARK: - Choosing a resolution

    /// Addresses are secrets, so what is remembered about one is filed under a digest of it.
    private static func key(for url: URL) -> String {
        YTDLP.digest(of: url.absoluteString)
    }

    private func remember(_ info: VideoInfo, for url: URL) {
        let key = Self.key(for: url)
        guard heights[key] != info.height else { return }
        heights[key] = info.height
        var stored = Preferences.cameraHeights
        stored[key] = info.height
        Preferences.cameraHeights = stored
    }

    /// The address to play now.
    private func choose(among urls: [URL]) -> URL? {
        guard urls.count > 1 else { return urls.first }
        if avoided.isSuperset(of: urls) { avoidedUntil = [:] }
        let avoided = avoided
        let known = urls.map { avoided.contains($0) ? nil : heights[Self.key(for: $0)] }
        if let index = CameraQuality.pick(heights: known, needed: neededHeight, step: detailStep) {
            return urls[index]
        }
        // Nothing is known yet: stay, or start with the address written first.
        if let current = showing?.url, urls.contains(current), !avoided.contains(current) { return current }
        return urls.first { !avoided.contains($0) } ?? urls.first
    }

    /// Call when the size the window shows changed, in pixel rows of a 16:9 picture.
    func setNeededHeight(_ height: Int) {
        guard height != neededHeight else { return }
        neededHeight = height
        reconsider()
    }

    /// Call when the window's setting for detail changed.
    func setDetailStep(_ step: Int) {
        guard step != detailStep else { return }
        detailStep = step
        reconsider()
    }

    /// Changes to the address that suits the window, if that is not the one playing.
    private func reconsider() {
        let urls = urls()
        guard wantsPlayback, status == .playing, urls.count > 1,
              let showing, let best = choose(among: urls) else { return }
        if best == showing.url {
            // What plays is right after all, for example after a short look at a larger size.
            // Unless the other one got its picture in first: then it is what plays, and the
            // question is asked again.
            if !cancelReplacement() { reconsider() }
            return
        }
        guard replacement?.url != best else { return }
        guard cancelReplacement() else { return reconsider() }
        let id = newID()
        guard let client = try? makeClient(best, id: id) else { return }
        let height = heights[Self.key(for: best)].map { "\($0)p" } ?? L("另一個")
        note(L("視窗需要 %@p，改接 %@ 的串流", neededHeight, height))
        replacement = Connection(client: client, url: best, id: id)
        feed.setCandidate(id)
        client.start()
    }

    /// Gives up the connection that was to replace the one playing. Its pictures arrive on
    /// another thread, so it may have taken over in this very moment: then it is promoted
    /// instead, and false is returned.
    @discardableResult
    private func cancelReplacement() -> Bool {
        guard let next = replacement else { return true }
        guard feed.withdraw(next.id) else {
            promote(next.id)
            return false
        }
        next.client.stop()
        replacement = nil
        return true
    }

    /// The replacement's first picture is on screen: it is the connection now.
    private func promote(_ id: Int) {
        guard let next = replacement, next.id == id else { return }
        showing?.client.stop()
        showing = next
        replacement = nil
        showingID = id
        videoInfo = next.info ?? videoInfo
        stats.reset()
        if let info = next.info {
            note(L("已切換到 %@×%@", info.width, info.height))
        }
    }

    /// Finds out the resolution of an address that has never been played, one at a time.
    private func probeNext() {
        let urls = urls()
        let avoided = avoided
        guard probe == nil, wantsPlayback, status == .playing, urls.count > 1,
              let url = urls.first(where: {
                  heights[Self.key(for: $0)] == nil && !avoided.contains($0) && $0 != showing?.url && $0 != replacement?.url
              }) else { return }
        let id = newID()
        guard let client = try? RTSPClient(url: url) else {
            avoid(url)
            return probeNext()
        }
        let finish: (VideoInfo?) -> Void = { [weak self] info in
            DispatchQueue.main.async {
                guard let self, self.probe?.id == id else { return }
                self.probe?.client.stop()
                self.probe = nil
                if let info {
                    self.note(L("量到另一個串流：%@×%@", info.width, info.height))
                    self.remember(info, for: url)
                    self.reconsider()
                } else {
                    self.note(L("量不到其中一個串流的解析度，先不用它"))
                    self.avoid(url)
                }
                self.probeNext()
            }
        }
        client.onVideoInfo = { finish($0) }
        client.onState = { state in
            if case .failed = state { finish(nil) }
        }
        probe = Connection(client: client, url: url, id: id)
        client.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { finish(nil) }
    }

    // MARK: - Connecting

    private func connect() {
        dropConnections()
        let attempt = showingID

        guard let url = choose(among: urls()) else {
            return setStatus(.needsSetup)
        }
        setStatus(.connecting)
        note(L("連線到 %@:%@", url.host ?? "?", url.port ?? 554))
        do {
            let client = try makeClient(url, id: attempt)
            showing = Connection(client: client, url: url, id: attempt)
            stats.reset()
            feed.setOwner(attempt, flush: true)
            client.start()
        } catch {
            fail(error.localizedDescription, attempt: attempt)
        }
    }

    private func makeClient(_ url: URL, id: Int) throws -> RTSPClient {
        let client = try RTSPClient(url: url)
        let feed = feed
        let stats = stats
        let name = name()

        client.onLog = { log("[\(name)] \($0)") }
        client.onSampleBuffer = { [weak self, weak client] buffer in
            switch feed.enqueue(buffer, from: id) {
            case .shown:
                stats.count(bytes: CMSampleBufferGetTotalSampleSize(buffer))
            case .tookOver:
                DispatchQueue.main.async { self?.promote(id) }
            case .needsKeyframe(let reason, let tookOver):
                log(L("[%@] 解碼失敗：%@，等待下一個關鍵影格", name, reason))
                client?.requireKeyframe()
                if tookOver {
                    DispatchQueue.main.async { self?.promote(id) }
                }
            case .dropped:
                break
            }
        }
        client.onVideoInfo = { [weak self] info in
            log(L("[%@] 影像：%@ %@×%@", name, info.codec.rawValue, info.width, info.height))
            DispatchQueue.main.async {
                guard let self else { return }
                if id == self.showing?.id {
                    self.showing?.info = info
                    self.videoInfo = info
                } else if id == self.replacement?.id {
                    self.replacement?.info = info
                } else {
                    return
                }
                self.remember(info, for: url)
            }
        }
        client.onState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                if id == self.replacement?.id {
                    guard case .failed(let error) = state else { return }
                    if self.cancelReplacement() {
                        self.note(L("另一個解析度的串流接不上：%@。維持原來的", error.localizedDescription))
                        self.avoid(url)
                        return
                    }
                    // It had taken over just before failing: it fails as the connection it now is.
                }
                guard id == self.showingID else { return }
                switch state {
                case .playing:
                    self.note(L("開始播放"))
                    self.retryDelay = 1
                    self.setStatus(.playing)
                    self.reconsider()
                    self.probeNext()
                case .failed(let error):
                    self.fail(error.localizedDescription, attempt: id)
                default:
                    break
                }
            }
        }
        return client
    }

    private func fail(_ message: String, attempt: Int) {
        guard attempt == showingID else { return }
        // With other addresses to fall back on, the next try uses one of those.
        if let url = showing?.url { avoid(url) }
        dropConnections()
        let waiting = showingID
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        note(L("失敗：%@。%@ 秒後重試", message, Int(delay)))
        setStatus(.retrying(message))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, waiting == self.showingID, self.wantsPlayback else { return }
            self.connect()
        }
    }

    private func setStatus(_ newStatus: Status) {
        guard status != newStatus else { return }
        status = newStatus
        onStatus?(newStatus)
    }

    /// One line describing the stream, for the debug window.
    func summary() -> String {
        let (fps, mbps) = stats.rates()
        let state: String
        switch status {
        case .needsSetup: state = L("尚未設定")
        case .connecting: state = L("連線中")
        case .playing: state = L("播放中")
        case .paused: state = L("已暫停")
        case .retrying: state = L("等待重試")
        }
        guard status == .playing, let videoInfo else { return L("%@：%@", name(), state) }
        return String(format: LFormat("%@：%@ · %@ %d×%d · %.1f fps · %.2f Mbps"),
                      name(), state, videoInfo.codec.rawValue, videoInfo.width, videoInfo.height, fps, mbps)
    }
}
