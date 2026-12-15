import AVFoundation
import Foundation
import RTSPKit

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

/// A switch that one thread sets and another reads.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// Owns one window's connection to its camera: plays the URL into `displayLayer`
/// and reconnects with a growing delay when the stream drops.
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
    /// The camera's URL, or nil when the window has none.
    private let url: () -> URL?
    private var client: RTSPClient?
    /// Raised when the current connection is given up.
    private var cancelled: Flag?
    /// Bumped on every new attempt so results of an older attempt are ignored.
    private var generation = 0
    private var retryDelay: TimeInterval = 1
    private var wantsPlayback = false

    init(name: @escaping () -> String, url: @escaping () -> URL?) {
        self.name = name
        self.url = url
    }

    private func note(_ message: String) {
        log("[\(name())] \(message)")
    }

    /// Starts playing, or restarts with the current URL.
    func start() {
        wantsPlayback = true
        retryDelay = 1
        connect()
    }

    /// Stops playing and forgets the stream, when the window switches to another kind of source.
    func stop() {
        wantsPlayback = false
        generation += 1
        dropClient()
        videoInfo = nil
        setStatus(.needsSetup)
    }

    /// Stops playing until `start()` is called, for example while the screen is asleep.
    func pause() {
        guard wantsPlayback else { return }
        wantsPlayback = false
        generation += 1
        dropClient()
        note("暫停串流")
        setStatus(.paused)
    }

    func resumeIfPaused() {
        if status == .paused {
            start()
        }
    }

    /// Lets go of the current connection. Stopping it takes a moment on its own queue, and a
    /// frame may still arrive meanwhile; `cancelled` keeps that frame out of the picture of
    /// the connection that replaces it.
    private func dropClient() {
        cancelled?.set()
        cancelled = nil
        client?.stop()
        client = nil
    }

    private func connect() {
        generation += 1
        let attempt = generation
        dropClient()

        guard let url = url() else {
            return setStatus(.needsSetup)
        }
        setStatus(.connecting)
        note("連線到 \(url.host ?? "?"):\(url.port ?? 554)")
        do {
            try play(url, attempt: attempt)
        } catch {
            fail(error.localizedDescription, attempt: attempt)
        }
    }

    private func play(_ url: URL, attempt: Int) throws {
        let client = try RTSPClient(url: url)
        let renderer = displayLayer.sampleBufferRenderer
        let stats = stats
        let name = name()

        client.onLog = { log("[\(name)] \($0)") }
        let cancelled = Flag()
        self.cancelled = cancelled
        client.onSampleBuffer = { [weak client] buffer in
            guard !cancelled.isSet else { return }
            stats.count(bytes: CMSampleBufferGetTotalSampleSize(buffer))
            if renderer.status == .failed {
                // The decoder gave up; it can only restart from a keyframe.
                log("[\(name)] 解碼失敗：\(renderer.error?.localizedDescription ?? "未知錯誤")，等待下一個關鍵影格")
                renderer.flush()
                client?.requireKeyframe()
                return
            }
            renderer.enqueue(buffer)
        }
        client.onVideoInfo = { [weak self] info in
            log("[\(name)] 影像：\(info.codec.rawValue) \(info.width)×\(info.height)")
            DispatchQueue.main.async {
                guard let self, attempt == self.generation else { return }
                self.videoInfo = info
            }
        }
        client.onState = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, attempt == self.generation else { return }
                switch state {
                case .playing:
                    self.note("開始播放")
                    self.retryDelay = 1
                    self.setStatus(.playing)
                case .failed(let error):
                    self.fail(error.localizedDescription, attempt: attempt)
                default:
                    break
                }
            }
        }
        self.client = client
        stats.reset()
        renderer.flush()
        client.start()
    }

    private func fail(_ message: String, attempt: Int) {
        guard attempt == generation else { return }
        dropClient()
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        note("失敗：\(message)。\(Int(delay)) 秒後重試")
        setStatus(.retrying(message))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, attempt == self.generation, self.wantsPlayback else { return }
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
        case .needsSetup: state = "尚未設定"
        case .connecting: state = "連線中"
        case .playing: state = "播放中"
        case .paused: state = "已暫停"
        case .retrying: state = "等待重試"
        }
        guard status == .playing, let videoInfo else { return "\(name())：\(state)" }
        return String(format: "%@：%@ · %@ %d×%d · %.1f fps · %.2f Mbps",
                      name(), state, videoInfo.codec.rawValue, videoInfo.width, videoInfo.height, fps, mbps)
    }
}
