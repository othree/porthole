import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

extension NSScreen {
    /// A stable identifier for the display, the same across restarts and reconnects.
    var stableID: String {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
        else { return localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// The area desktop widgets are laid out in: the whole screen below the menu bar.
    /// Measured on macOS 27: widgets ignore the Dock and are placed against the screen edges.
    var widgetArea: CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: visibleFrame.maxY - frame.minY)
    }
}

final class PlayerPanel: NSPanel {
    // A borderless panel refuses key status by default; allow it so the context menu works normally.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The video window: a borderless, rounded panel that looks like a desktop widget.
/// Holds what a window is playing, where the camera client can read it.
final class CurrentSource {
    var source: StreamSource = .empty
}

final class PlayerWindowController: NSObject, WKNavigationDelegate {
    static let cornerRadius: CGFloat = 22
    private static let snapThreshold: CGFloat = 14

    let id: UUID
    let stream: StreamController
    /// Builds the context menu shown on right-click.
    var makeMenu: (() -> NSMenu)?
    /// Frames of the other video windows, so a new window does not open on top of one.
    var otherFrames: (() -> [CGRect])?

    private let settings: SettingsStore
    private let spec = GridSpec()
    private let panel: PlayerPanel
    private let videoView: VideoView
    private let overlay = GridOverlayController()
    private var dragStart: (mouse: CGPoint, origin: CGPoint)?
    private var dragMoved = false
    /// Present while the window shows a web page or YouTube's embedded player.
    private var webView: WKWebView?
    /// Present while a YouTube stream found by yt-dlp is playing in the system player.
    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var itemObservation: NSKeyValueObservation?
    private var failureObserver: NSObjectProtocol?
    /// Bumped whenever the source is (re)started, so a late yt-dlp answer for an older start is ignored.
    private var sourceGeneration = 0
    /// How often in a row the system player failed; after two, YouTube falls back to the embedded player.
    private var nativeFailures = 0
    /// How YouTube is being shown, for the debug window.
    private var youtubeMode: String?

    /// One stream the window can switch to.
    struct Choice: Identifiable {
        /// Identifies the choice between launches: a video ID, or the address as written.
        var key: String
        var title: String
        var source: StreamSource

        var id: String { key }

        /// The address to open the stream with outside this app: the YouTube page, the web page or the camera URL.
        var url: URL? {
            switch source {
            case .youtube(_, let page): page
            case .web(let url), .rtsp(let url): url
            case .empty, .invalid: nil
            }
        }

        var isCamera: Bool {
            if case .rtsp = source { return true }
            return false
        }

        /// The cover image, for YouTube videos.
        var thumbnail: URL? {
            guard case .youtube(_, let page) = source,
                  let video = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value
            else { return nil }
            return URL(string: "https://i.ytimg.com/vi/\(video)/mqdefault.jpg")
        }
    }

    /// The window to pick a stream in, with cover images.
    private let picker = StreamPickerWindow()

    /// What is playing now. The camera client reads its address from here.
    private let current = CurrentSource()
    /// The streams to choose from, when the address is a YouTube channel or a list.
    private(set) var choices: [Choice] = [] {
        didSet { picker.model.choices = choices }
    }
    private var currentKey: String? {
        didSet { picker.model.current = currentKey }
    }
    /// What the address field lists, before channels are turned into their streams.
    private var entries: [StreamPlan.Entry] = []
    /// The YouTube channels among the entries.
    private var channels: [StreamPlan.Channel] { entries.compactMap(\.channel) }
    /// Non-nil when there is at least one channel.
    private var channel: [StreamPlan.Channel]? { channels.isEmpty ? nil : channels }
    /// Each channel's live streams as last fetched, by the address of its list.
    private var channelLists: [String: SavedChannel] = [:]
    /// When the oldest of the channel lists was fetched; nil while one is missing.
    private var choicesLoaded: Date? {
        let dates = channels.map { channelLists[$0.streams.absoluteString]?.loaded }
        return dates.contains(nil) ? nil : dates.compactMap { $0 }.min()
    }
    /// Set to fetch the lists again at the next start, whatever their age.
    private var listsAreStale = false
    /// In list-file mode: the file the list comes from.
    private var listFile: URL?
    /// Refreshes a channel's list, and retries when nothing was playable.
    private var listTimer: Timer?
    /// How many streams in a row turned out to be over or unplayable.
    private var skipped = 0
    /// Nothing is playable at the moment; the timer tries again.
    private var idle = false
    private var endObserver: NSObjectProtocol?
    private var infoTimer: Timer?
    /// The user paused this window. It stays paused until they press play, even across a sleep.
    private(set) var userPaused = false
    private var pausedAt: Date?
    /// Paused by the app because the window cannot be seen. Ends by itself when it can.
    private var autoPaused = false
    private var hideCheck: DispatchWorkItem?
    /// Set while starting a window that was paused when the app last quit.
    private var startPaused = false
    /// Gives access to the picture being shown, for the poster of a paused window.
    private var videoOutput: AVPlayerItemVideoOutput?
    /// Not playing, for either reason.
    var isPaused: Bool { userPaused || autoPaused }
    /// Whether the system player is showing a live broadcast rather than a video.
    private var nativeIsLive = false
    /// After this long a pause, playing again looks the stream up afresh instead of trusting the old address.
    /// `PORTHOLE_TRUSTED_PAUSE` overrides it, for testing.
    private static let trustedPause: TimeInterval =
        ProcessInfo.processInfo.environment["PORTHOLE_TRUSTED_PAUSE"].flatMap(Double.init) ?? 60
    /// Titles looked up for list entries that have no name.
    private var fetchedTitles: [String: String] = [:]
    /// A channel's list is refreshed this often, and when a stream ends.
    private static let listRefreshInterval: TimeInterval = 600

    // MARK: Saved lists

    /// A channel's live streams as last fetched, kept between launches so the window can
    /// start playing at once instead of waiting for the list.
    private struct SavedChannel: Codable {
        struct Item: Codable {
            var id: String
            var title: String
        }

        var loaded: Date
        var items: [Item]
    }

    private var channelCacheKey: String { "channelStreams.\(id.uuidString)" }
    private static let titleCacheKey = "streamTitles"

    private func saveChannelLists() {
        let wanted = Set(channels.map(\.streams.absoluteString))
        let kept = channelLists.filter { wanted.contains($0.key) }
        UserDefaults.standard.set(try? JSONEncoder().encode(kept), forKey: channelCacheKey)
    }

    /// Reads the saved lists of this window's channels, for those not fetched yet.
    private func restoreChannelLists() {
        guard let data = UserDefaults.standard.data(forKey: channelCacheKey),
              let saved = try? JSONDecoder().decode([String: SavedChannel].self, from: data)
        else { return }
        var restored = 0
        for channel in channels where channelLists[channel.streams.absoluteString] == nil {
            if let list = saved[channel.streams.absoluteString] {
                channelLists[channel.streams.absoluteString] = list
                restored += list.items.count
            }
        }
        if restored > 0 {
            log("[\(config.name)] 用上次存的直播清單（\(restored) 個）")
        }
    }

    /// Turns the entries into choices: a channel becomes its live streams, anything else stays one choice.
    private func rebuildChoices() {
        if fetchedTitles.isEmpty {
            // Titles looked up in earlier launches.
            fetchedTitles = UserDefaults.standard.dictionary(forKey: Self.titleCacheKey) as? [String: String] ?? [:]
        }
        let hasTool = YTDLP.shared.locate() != nil
        var seen = Set<String>()
        var result: [Choice] = []
        for entry in entries {
            guard let channel = entry.channel else {
                result.append(Choice(
                    key: entry.text, title: entry.name ?? fetchedTitles[entry.text] ?? Self.shortTitle(entry.text),
                    source: entry.source
                ))
                continue
            }
            guard hasTool else {
                // The list needs yt-dlp. Until it is installed, the channel stands for its current stream.
                result.append(Choice(
                    key: channel.live.absoluteString, title: entry.name ?? channel.name,
                    source: .youtube(embed: nil, page: channel.live)
                ))
                continue
            }
            for item in channelLists[channel.streams.absoluteString]?.items ?? [] {
                let source = StreamSource.parse("https://www.youtube.com/watch?v=\(item.id)")
                guard case .youtube = source else { continue }
                result.append(Choice(key: item.id, title: item.title, source: source))
            }
        }
        // The same stream listed twice is offered once.
        choices = result.filter { seen.insert($0.key).inserted }
        fetchTitles(for: entries.filter { $0.channel == nil })
    }

    private var inPlaylist: Bool { channel != nil || listFile != nil || !choices.isEmpty }

    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    /// The saved settings of this window. Falls back to defaults once the window was removed.
    private var config: WindowConfig {
        settings.window(id) ?? WindowConfig(id: id, name: "")
    }

    init(id: UUID, settings: SettingsStore) {
        self.id = id
        self.settings = settings
        let current = current
        stream = StreamController(
            name: { settings.window(id)?.name ?? "" },
            url: {
                if case .rtsp(let url) = current.source { return url }
                return nil
            }
        )
        let size = GridSpec().size(settings.window(id)?.widgetSize ?? .medium)
        panel = PlayerPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        videoView = VideoView(displayLayer: stream.displayLayer)
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false // dragging is handled here so it can snap
        panel.contentView = videoView
        videoView.controller = self
        videoView.onTogglePause = { [weak self] in self?.togglePause() }
        videoView.volumeControl.onToggleMute = { [weak self] in self?.toggleMute() }
        videoView.volumeControl.onVolume = { [weak self] value in self?.setVolume(value) }

        applyLevel()
        applyFillMode()

        stream.onStatus = { [weak self] status in self?.videoView.show(status) }
        videoView.show(stream.status)

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(ytdlpChanged), name: YTDLP.didChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: panel
        )
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            workspace.addObserver(self, selector: #selector(displayWentToSleep), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(displayWokeUp), name: name, object: nil)
        }
    }

    // MARK: - Visibility

    func show() {
        settings.update(id) { $0.hidden = false }
        panel.orderFrontRegardless()
        // A window paused when the app last quit comes back paused.
        startPaused = config.paused
        startSource()
        applyShowInfo()
    }

    func hide() {
        settings.update(id) { $0.hidden = true }
        panel.orderOut(nil)
        sourceGeneration += 1
        listTimer?.invalidate()
        listTimer = nil
        infoTimer?.invalidate()
        infoTimer = nil
        stream.pause()
        stopNative()
        videoView.setWebView(nil)
        webView = nil
    }

    /// Restarts playback, picking up a changed URL. Does nothing while the window is hidden.
    func reconnect() {
        guard panel.isVisible else { return }
        startPaused = false
        nativeFailures = 0
        skipped = 0
        // Fetch the channels' lists again.
        listsAreStale = true
        startSource()
    }

    /// Whether the window is showing YouTube, by either method.
    var isYouTube: Bool {
        if channel != nil { return true }
        if case .youtube = current.source { return true }
        return false
    }

    // MARK: - Source

    /// Works out what the window's address means and starts playing: one source, or one
    /// of several when the address is a YouTube channel or a list.
    private func startSource() {
        listTimer?.invalidate()
        listTimer = nil

        switch StreamPlan.parse(settings.url(for: id)) {
        case .single(let source):
            listFile = nil
            entries = []
            choices = []
            currentKey = nil
            play(source)

        case .list(let list):
            listFile = nil
            startList(list)

        case .channel(let channel):
            listFile = nil
            startList([StreamPlan.Entry(channel: channel, name: nil, text: channel.home.absoluteString, source: .empty)])

        case .file(let file):
            listFile = file
            guard let list = readListFile() else {
                entries = []
                choices = []
                startListTimer()
                return showIdle("讀不到清單檔案", retryLater: true)
            }
            startList(list)
        }
    }

    // MARK: Several streams to choose from

    /// Plays from a list of entries, fetching the live streams of the channels among them first if needed.
    private func startList(_ list: [StreamPlan.Entry]) {
        entries = list
        startListTimer()
        guard channel != nil, YTDLP.shared.locate() != nil else {
            rebuildChoices()
            return playCurrentChoice()
        }
        restoreChannelLists()
        rebuildChoices()
        let age = -(choicesLoaded ?? .distantPast).timeIntervalSinceNow
        // Wait while a channel's list is missing, or the window would start on a later entry.
        guard !choices.isEmpty, choicesLoaded != nil else {
            showIdle("正在取得直播清單…", retryLater: false)
            return loadChannels { [weak self] in
                guard let self, self.panel.isVisible else { return }
                self.playCurrentChoice()
            }
        }
        // Start with what is at hand. Old lists are refreshed meanwhile; a stream that has
        // ended since is noticed when it is looked up, and skipped.
        playCurrentChoice()
        if listsAreStale || age >= Self.listRefreshInterval {
            listsAreStale = false
            loadChannels { [weak self] in self?.playIfIdle() }
        }
    }

    private func playIfIdle() {
        guard idle, panel.isVisible else { return }
        skipped = 0
        playCurrentChoice()
    }

    /// Reads the list file. Nil when it cannot be read.
    private func readListFile() -> [StreamPlan.Entry]? {
        guard let listFile else { return nil }
        guard let text = try? String(contentsOf: listFile, encoding: .utf8) else {
            log("[\(config.name)] 讀不到清單檔案 \(listFile.lastPathComponent)")
            return nil
        }
        return StreamPlan.entries(inFile: text)
    }

    private func startListTimer() {
        listTimer = Timer.scheduledTimer(withTimeInterval: Self.listRefreshInterval, repeats: true) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            // Pick up edits to the list file.
            if self.listFile != nil, let list = self.readListFile(), list != self.entries {
                self.entries = list
                self.rebuildChoices()
                log("[\(self.config.name)] 清單檔案有更新，現在 \(self.choices.count) 個串流")
            }
            if self.channel != nil {
                // Keep the lists current; start playing if a stream appeared while there was none.
                self.loadChannels { [weak self] in self?.playIfIdle() }
            } else {
                self.playIfIdle()
            }
        }
    }

    /// Fetches the live streams of every channel, side by side. A channel whose fetch fails keeps its old list.
    private func loadChannels(then: @escaping () -> Void) {
        let wanted = channels
        guard !wanted.isEmpty, YTDLP.shared.locate() != nil else {
            rebuildChoices()
            return then()
        }
        let name = config.name
        var pending = wanted.count
        for channel in wanted {
            YTDLP.shared.liveStreams(for: channel.streams) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let list):
                    self.channelLists[channel.streams.absoluteString] = SavedChannel(
                        loaded: Date(),
                        items: list.map { .init(id: $0.id, title: StreamSource.windowName(fromTitle: $0.title, limit: 48)) }
                    )
                    log("[\(name)] \(channel.name) 有 \(list.count) 個直播")
                case .failure(let error):
                    log("[\(name)] 無法取得 \(channel.name) 的直播清單：\(error.localizedDescription)")
                }
                pending -= 1
                guard pending == 0 else { return }
                // A hidden window still keeps the list and tells whoever asked; it just plays nothing.
                self.saveChannelLists()
                self.rebuildChoices()
                then()
            }
        }
    }

    /// Plays the stream chosen last time, or the first one.
    private func playCurrentChoice() {
        let key = currentKey ?? config.selectedStream
        guard let choice = choices.first(where: { $0.key == key }) ?? choices.first else {
            return showIdle(channel != nil ? "目前沒有直播" : "清單是空的", retryLater: true)
        }
        currentKey = choice.key
        log("[\(config.name)] 播放「\(choice.title)」")
        play(choice.source)
    }

    /// Switches to one of the choices: the user's pick, or the next one after a stream ended.
    func select(_ key: String, byUser: Bool = true) {
        guard choices.contains(where: { $0.key == key }) else { return }
        currentKey = key
        settings.update(id) { $0.selectedStream = key }
        nativeFailures = 0
        if byUser {
            skipped = 0
        }
        playCurrentChoice()
    }

    /// The current stream ended or cannot be played: move on to the next one.
    private func advance() {
        skipped += 1
        nativeFailures = 0
        let oldIndex = choices.firstIndex { $0.key == currentKey }
        let pickNext = { [weak self] in
            guard let self, self.panel.isVisible else { return }
            guard !self.choices.isEmpty, self.skipped <= self.choices.count else {
                return self.showIdle(self.channel != nil ? "目前沒有直播" : "清單裡目前沒有可播放的串流", retryLater: true)
            }
            let next: Int
            if let index = self.choices.firstIndex(where: { $0.key == self.currentKey }) {
                next = (index + 1) % self.choices.count
            } else {
                // The ended stream is gone from the refreshed list; what follows it has moved into its place.
                next = (oldIndex ?? 0) % self.choices.count
            }
            self.select(self.choices[next].key, byUser: false)
        }
        // A stream that ended is a reason to look at the channel again, but not more than once a minute.
        if channel != nil, -(choicesLoaded ?? .distantPast).timeIntervalSinceNow > 60 {
            showIdle("正在取得直播清單…", retryLater: false)
            loadChannels(then: pickNext)
        } else {
            pickNext()
        }
    }

    /// Shows a message in place of the picture. With `retryLater` the timer starts playback again.
    private func showIdle(_ text: String, retryLater: Bool) {
        sourceGeneration += 1
        stopNative()
        stream.stop()
        videoView.setWebView(nil)
        webView = nil
        youtubeMode = nil
        current.source = .empty
        // A window that starts paused keeps waiting for its source; anything else is no longer paused.
        if !startPaused {
            setUserPaused(false)
        }
        updatePauseButton()
        idle = retryLater
        if retryLater {
            log("[\(config.name)] \(text)，\(Int(Self.listRefreshInterval / 60)) 分鐘後再試")
        }
        videoView.showMessage(text)
    }

    /// Whether a click on the window has anything to offer.
    var hasChoices: Bool { inPlaylist && YTDLP.shared.locate() != nil || !choices.isEmpty }

    /// The menu shown when the window is clicked: the streams to choose from.
    func choiceMenu() -> NSMenu? {
        guard hasChoices else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if choices.isEmpty {
            let item = NSMenuItem(title: "目前沒有直播", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for choice in choices {
            menu.addItem(ActionItem(choice.title, checked: choice.key == currentKey) { [weak self] in
                self?.select(choice.key)
            })
        }
        if channel != nil {
            menu.addItem(.separator())
            menu.addItem(ActionItem("重新整理清單") { [weak self] in
                guard let self else { return }
                self.loadChannels { [weak self] in self?.playIfIdle() }
            })
        }
        return menu
    }

    /// A stand-in title for a list entry: the address without its scheme.
    private static func shortTitle(_ address: String) -> String {
        let text = address.replacingOccurrences(of: #"^[a-z]+://(www\.)?"#, with: "", options: .regularExpression)
        return StreamSource.windowName(fromTitle: text, limit: 48)
    }

    /// Looks up the titles of YouTube entries that were given no name, for the menu.
    private func fetchTitles(for entries: [StreamPlan.Entry]) {
        for entry in entries where entry.name == nil && fetchedTitles[entry.text] == nil {
            guard case .youtube(_, let page) = entry.source,
                  let lookup = StreamSource.youtubeTitleLookupURL(forPage: page)
            else { continue }
            Task { @MainActor [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: lookup),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let title = object["title"] as? String, let self
                else { return }
                let short = StreamSource.windowName(fromTitle: title, limit: 48)
                self.fetchedTitles[entry.text] = short
                var saved = UserDefaults.standard.dictionary(forKey: Self.titleCacheKey) as? [String: String] ?? [:]
                saved[entry.text] = short
                UserDefaults.standard.set(saved, forKey: Self.titleCacheKey)
                if let index = self.choices.firstIndex(where: { $0.key == entry.text }) {
                    self.choices[index].title = short
                }
            }
        }
    }

    // MARK: One source

    /// Plays one source: a camera stream, a YouTube video or a web page.
    private func play(_ source: StreamSource) {
        sourceGeneration += 1
        let generation = sourceGeneration
        let name = config.name
        stopNative()
        current.source = source
        idle = false
        autoPaused = false
        defer { updatePauseButton() }
        if startPaused {
            // Paused when the app last quit: show the saved picture and wait for the play button.
            startPaused = false
            userPaused = true
            pausedAt = .distantPast
            stream.stop()
            videoView.setWebView(nil)
            webView = nil
            youtubeMode = nil
            let poster = Poster.load(for: id)
            videoView.setPoster(poster)
            videoView.showMessage(poster == nil ? "已暫停" : nil)
            log("[\(name)] 上次是暫停的，維持暫停")
            return
        }
        setUserPaused(false)

        switch source {
        case .youtube(let embed, let page):
            let hasTool = YTDLP.shared.locate() != nil
            // With other streams to turn to, one that keeps failing is skipped.
            if inPlaylist, hasTool, nativeFailures >= 2 {
                log("[\(name)] 播放連續失敗，換下一個")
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
            videoView.showMessage("正在取得 YouTube 串流…")
            log("[\(name)] 用 yt-dlp 查詢 YouTube 串流")
            YTDLP.shared.streamURL(for: page) { [weak self] result in
                guard let self, generation == self.sourceGeneration, self.panel.isVisible else { return }
                switch result {
                case .success(let found):
                    // In a list, a broadcast that is over is skipped instead of replaying its recording.
                    if self.inPlaylist, found.isOffAir {
                        log("[\(name)] 這個直播已經結束或尚未開始")
                        self.nativeIsLive = true
                        self.streamEnded()
                    } else {
                        self.playNative(found.url, live: found.liveStatus == "is_live")
                    }
                case .failure(let error):
                    log("[\(name)] \(error.localizedDescription)")
                    if self.inPlaylist {
                        self.advance()
                    } else {
                        self.showYouTubeWeb(embed, page: page)
                    }
                }
            }
        case .web(let url):
            log("[\(name)] 顯示網頁 \(url.host ?? "")")
            youtubeMode = nil
            videoView.setSoundAvailable(false)
            showWeb().load(URLRequest(url: url))
        case .invalid:
            log("[\(name)] 網址格式不正確")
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

    private func playNative(_ url: URL, live: Bool) {
        let name = config.name
        log("[\(name)] 取得串流（\(url.host ?? "")），用系統播放器播放")
        let item = AVPlayerItem(url: url)
        item.preferredMaximumResolution = preferredResolution()
        // Lets the picture on screen be saved as a poster when the window is paused.
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        videoOutput = output
        let player = AVPlayer(playerItem: item)
        player.volume = Float(config.volume)
        player.isMuted = config.muted
        nativeIsLive = live
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = config.fillMode == .fill ? .resizeAspectFill : .resizeAspect
        self.player = player
        playerLayer = layer
        youtubeMode = "系統播放器"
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
                    log("[\(name)] 開始播放 \(Int(size.width))×\(Int(size.height))")
                    self.nativeFailures = 0
                    self.skipped = 0
                case .failed:
                    self.nativeFailed(item.error?.localizedDescription ?? "未知錯誤")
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
            self?.nativeFailed(error?.localizedDescription ?? "播放中斷")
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
    private func preferredResolution() -> CGSize {
        let scale = panel.screen?.backingScaleFactor ?? 2
        let width = panel.frame.width * scale
        let height = panel.frame.height * scale
        // A 16:9 picture that fills the window is as tall as the window or as wide, whichever asks more;
        // one that fits inside needs less.
        let needed = config.fillMode == .fill ? max(height, width * 9 / 16) : min(height, width * 9 / 16)
        let rung = [144, 240, 360, 480, 720, 1080].first { CGFloat($0) >= needed } ?? 1080
        return CGSize(width: CGFloat(rung) * 16 / 9, height: CGFloat(rung))
    }

    /// Call when the window's size, screen or fill mode changed.
    private func updatePreferredResolution() {
        guard let item = player?.currentItem else { return }
        let size = preferredResolution()
        if item.preferredMaximumResolution != size {
            item.preferredMaximumResolution = size
            log("[\(config.name)] 視窗大小改變，解析度上限改為 \(Int(size.height))p")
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
        infoTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.videoView.showInfo(self.infoText())
        }
    }

    /// The summary without the window's name, which the window does not need to be told.
    private func infoText() -> String {
        var text = summary()
        // Small windows have little room: drop what the picture already says.
        for prefix in ["\(config.name)：", "YouTube（系統播放器）· ", "播放中 · "] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        return text
    }

    /// The one place that decides what follows the end of the current stream, however the end
    /// was noticed: the player reached it, yt-dlp reported the broadcast over, or playback
    /// could not be picked up again after a pause.
    ///
    /// - Several streams to choose from: the next one, and after the last the first again.
    /// - One video: it plays again from the start.
    /// - One live broadcast from a channel or a list: the list is fetched again, in case
    ///   something else came on air.
    /// - One live broadcast on its own: nothing; there is nothing else to show.
    private func streamEnded() {
        let name = config.name
        if choices.count > 1 {
            log("[\(name)] 播放結束，換下一個")
            advance()
        } else if let player, !nativeIsLive {
            log("[\(name)] 播放結束，從頭重播")
            player.seek(to: .zero)
            player.play()
        } else if inPlaylist {
            log("[\(name)] 直播結束，重新看清單")
            advance()
        } else {
            log("[\(name)] 直播結束")
        }
    }

    private func nativeFailed(_ message: String) {
        guard player != nil else { return }
        nativeFailures += 1
        log("[\(config.name)] 系統播放器失敗：\(message)。重新查詢串流")
        play(current.source)
    }

    private func stopNative() {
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
        player?.pause()
        player = nil
        videoOutput = nil
        playerLayer = nil
        videoView.setPlayerLayer(nil)
        videoView.setSoundAvailable(false)
    }

    // MARK: YouTube and web pages, shown in a web view

    /// The fallback when yt-dlp is missing or failed: YouTube's embedded player, or for a
    /// page that cannot be embedded, the page itself.
    private func showYouTubeWeb(_ embed: URL?, page: URL) {
        videoView.showMessage(nil)
        guard let embed else {
            log("[\(config.name)] 這個網址無法內嵌，直接顯示 YouTube 頁面")
            youtubeMode = "網頁"
            showWeb().load(URLRequest(url: page))
            return
        }
        log("[\(config.name)] 用 YouTube 內嵌播放器播放")
        youtubeMode = "內嵌播放器"
        applyVolume()
        showWeb().loadHTMLString(
            Self.youtubePage(embed: embed, fill: config.fillMode == .fill),
            // YouTube refuses to play in a page that does not identify itself with a web address.
            baseURL: URL(string: "https://porthole.local/")
        )
    }

    private func showWeb() -> WKWebView {
        stream.stop()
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
        for delay in [1.0, 3.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                guard let self, let webView, self.webView === webView else { return }
                self.applyVolume()
            }
        }
    }

    /// A page holding only the YouTube player. With `fill` the 16:9 player covers the
    /// window and is cropped, like the camera view; otherwise it fits inside.
    private static func youtubePage(embed: URL, fill: Bool) -> String {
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

    /// Whether what is playing comes from the local network rather than the internet.
    var isLocalNetwork: Bool {
        if case .rtsp(let url) = current.source, let host = url.host { return StreamSource.isLocalHost(host) }
        return false
    }

    /// For a camera: how many bytes of video arrived so far, from which the caller works out a rate.
    var cameraBytesReceived: Int64? {
        guard panel.isVisible, !isPaused, player == nil, case .rtsp = current.source, stream.status == .playing else { return nil }
        return stream.stats.totalBytes
    }

    /// For YouTube in the system player: the bitrate of the quality being played. The download
    /// itself comes in bursts and runs ahead of playback, so its momentary speed says little.
    var playerMbps: Double? {
        // A paused stream uses no bandwidth.
        guard panel.isVisible, !isPaused, let item = player?.currentItem else { return nil }
        return max(item.accessLog()?.events.last?.indicatedBitrate ?? 0, 0) / 1_000_000
    }

    /// The window's state as a symbol and a few words, for the list in the menu bar menu.
    var statusBadge: (symbol: String, text: String) {
        guard panel.isVisible else { return ("eye.slash", "已隱藏") }
        if userPaused { return ("pause.fill", "已暫停") }
        if autoPaused { return ("pause.circle", "看不到視窗，自動暫停中") }
        if idle { return ("exclamationmark.triangle", "沒有可播放的串流") }
        if let player {
            return player.timeControlStatus == .playing ? ("play.fill", "播放中") : ("hourglass", "緩衝中")
        }
        if webView != nil { return ("play.fill", youtubeMode == nil ? "顯示網頁" : "播放中") }
        if case .rtsp = current.source {
            switch stream.status {
            case .playing: return ("play.fill", "播放中")
            case .connecting: return ("hourglass", "連線中")
            case .retrying: return ("exclamationmark.triangle", "連線失敗，等待重試")
            case .paused: return ("pause.fill", "已暫停")
            case .needsSetup: return ("questionmark.circle", "尚未設定")
            }
        }
        if case .empty = current.source, !inPlaylist { return ("questionmark.circle", "尚未設定") }
        return ("hourglass", "準備中")
    }

    /// One line describing what the window is playing, for the debug window.
    func summary() -> String {
        if userPaused {
            return "\(config.name)：已暫停"
        }
        if autoPaused {
            return "\(config.name)：看不到視窗，自動暫停中"
        }
        if idle || (inPlaylist && current.source == .empty) {
            return "\(config.name)：沒有播放中的串流（清單 \(choices.count) 個）"
        }
        switch current.source {
        case .youtube:
            guard let player, let item = player.currentItem, youtubeMode == "系統播放器" else {
                return "\(config.name)：YouTube（\(youtubeMode ?? "查詢中")）"
            }
            let size = item.presentationSize
            // The bitrate the stream is encoded at, not the speed of the connection.
            let mbps = max(item.accessLog()?.events.last?.indicatedBitrate ?? 0, 0) / 1_000_000
            return String(format: "%@：YouTube（系統播放器）· %d×%d · %.2f Mbps",
                          config.name, Int(size.width), Int(size.height), mbps)
        case .web(let url): return "\(config.name)：網頁 \(url.host ?? "")"
        default: return stream.summary()
        }
    }

    /// Closes the window for good, when it was removed from the settings.
    func close() {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        sourceGeneration += 1
        listTimer?.invalidate()
        infoTimer?.invalidate()
        picker.close()
        UserDefaults.standard.removeObject(forKey: channelCacheKey)
        Poster.remove(for: id)
        hideCheck?.cancel()
        stream.pause()
        stopNative()
        panel.orderOut(nil)
    }

    // MARK: - Pause

    /// Whether there is something playing that can be paused: a camera, or YouTube by either method.
    var canPause: Bool {
        if userPaused { return true }
        if player != nil || youtubeMode == "內嵌播放器" { return true }
        if case .rtsp = current.source { return true }
        return false
    }

    /// Pauses, or plays again from the newest point of the stream.
    func togglePause() {
        guard panel.isVisible, canPause else { return }
        if userPaused {
            setUserPaused(false)
            autoPaused = false
            resume()
        } else {
            log("[\(config.name)] 暫停")
            // Keep the picture, so the window has something to show if the app is restarted.
            savePoster()
            setUserPaused(true)
            if !autoPaused {
                pausedAt = Date()
                stopPlayback()
            }
        }
        updatePauseButton()
    }

    /// Records the user's pause, so it survives a restart. A window that is no longer paused has no poster.
    private func setUserPaused(_ paused: Bool) {
        userPaused = paused
        if config.paused != paused {
            settings.update(id) { $0.paused = paused }
        }
        if !paused {
            Poster.remove(for: id)
            videoView.setPoster(nil)
        }
    }

    /// Saves the picture now on screen, for a paused window to show after a restart.
    private func savePoster() {
        if let item = player?.currentItem, let output = videoOutput,
           let buffer = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) {
            Poster.save(buffer, for: id)
        } else if player == nil, case .rtsp = current.source,
                  let buffer = stream.displayLayer.sampleBufferRenderer.displayedPixelBuffer() {
            Poster.save(buffer, for: id)
        }
    }

    /// Stops whatever is playing, keeping the last picture on screen.
    private func stopPlayback() {
        if let player {
            player.pause()
        } else if youtubeMode == "內嵌播放器" {
            postToEmbeddedPlayer(#"[["pauseVideo",[]]]"#)
        } else {
            stream.pause()
        }
    }

    // MARK: Pausing what cannot be seen

    /// Whether the window's sound is on: such a window keeps playing when it cannot be seen.
    private var isAudible: Bool { hasSound && !config.muted }

    @objc private func visibilityChanged() {
        hideCheck?.cancel()
        if panel.occlusionState.contains(.visible) {
            guard autoPaused else { return }
            autoPaused = false
            guard !userPaused, panel.isVisible else { return }
            log("[\(config.name)] 又看得到了，繼續播放")
            resume()
            updatePauseButton()
        } else {
            // Wait a moment: moving between desktops and Mission Control hide windows briefly.
            let check = DispatchWorkItem { [weak self] in self?.pauseIfHidden() }
            hideCheck = check
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: check)
        }
    }

    private func pauseIfHidden() {
        guard settings.pauseWhenHidden, panel.isVisible, !panel.occlusionState.contains(.visible),
              !isPaused, !isAudible, player != nil || youtubeMode == "內嵌播放器" || stream.status == .playing
        else { return }
        log("[\(config.name)] 看不到視窗（在別的桌面或被蓋住），暫停")
        autoPaused = true
        pausedAt = Date()
        stopPlayback()
    }

    /// Called when the sound is switched: a hidden window that fell silent is paused, one that became audible plays.
    private func soundChangedWhileHidden() {
        guard !panel.occlusionState.contains(.visible) else { return }
        if autoPaused, isAudible, !userPaused {
            autoPaused = false
            resume()
        } else {
            pauseIfHidden()
        }
    }

    /// Plays again after a pause. A live stream may have ended meanwhile; every path here
    /// ends in the ordinary handling of that (`streamEnded`), so the next stream comes on
    /// just as if the end had been watched.
    private func resume() {
        let name = config.name
        let pausedFor = -(pausedAt ?? Date()).timeIntervalSinceNow
        pausedAt = nil

        guard let player, let item = player.currentItem else {
            if case .rtsp = current.source {
                // A camera has no past to resume from: connecting again shows the present.
                log("[\(name)] 繼續播放")
                videoView.showMessage(nil)
                stream.start()
            } else {
                // The embedded player, or a window that started paused: load it afresh, which
                // also puts a live stream at its newest point.
                log("[\(name)] 繼續播放")
                play(current.source)
            }
            return
        }
        guard nativeIsLive else {
            // A video has no "now"; carry on where it stopped.
            log("[\(name)] 繼續播放")
            return player.play()
        }
        guard pausedFor <= Self.trustedPause else {
            // After a longer pause the broadcast may be over and its address expired. Looking it
            // up again starts at the newest point, and notices a broadcast that has ended.
            log("[\(name)] 繼續播放，暫停了 \(Int(pausedFor)) 秒，重新查詢串流")
            return play(current.source)
        }
        // A short pause: jump to what is being broadcast now.
        player.seek(to: .positiveInfinity) { _ in
            DispatchQueue.main.async {
                guard let end = item.seekableTimeRanges.last?.timeRangeValue.end else { return }
                let behind = max(end.seconds - item.currentTime().seconds, 0)
                log(String(format: "[%@] 已跳到最新的位置（落後直播 %.0f 秒）", name, behind))
            }
        }
        player.play()
        // If nothing moves after that, the broadcast ended during the pause: look it up to find out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.player === player, player.currentItem === item, !self.isPaused,
                  player.timeControlStatus != .playing
            else { return }
            log("[\(name)] 繼續播放後沒有畫面，重新查詢串流")
            self.play(self.current.source)
        }
    }

    private func updatePauseButton() {
        videoView.setPause(available: canPause, paused: userPaused)
    }

    /// The embedded player takes commands as messages posted to its frame.
    private func postToEmbeddedPlayer(_ commands: String) {
        webView?.evaluateJavaScript("""
        (function(){var f=document.querySelector('iframe');if(!f)return;
        \(commands).forEach(function(c){f.contentWindow.postMessage(JSON.stringify({event:'command',func:c[0],args:c[1]}),'*');});})()
        """)
    }

    // MARK: - Volume

    /// Whether the window is playing something whose volume can be set.
    var hasSound: Bool {
        player != nil || youtubeMode == "內嵌播放器"
    }

    /// Mutes or unmutes. Returns the new state.
    @discardableResult
    func toggleMute() -> (volume: Double, muted: Bool) {
        settings.update(id) { $0.muted.toggle() }
        applyVolume()
        soundChangedWhileHidden()
        return (config.volume, config.muted)
    }

    /// Sets the volume from a slider. Dragging to the bottom mutes and keeps the previous
    /// volume for the next unmute; anything above unmutes. Returns the new state.
    @discardableResult
    func setVolume(_ value: Double) -> (volume: Double, muted: Bool) {
        settings.update(id) {
            if value < 0.03 {
                $0.muted = true
            } else {
                $0.volume = min(value, 1)
                $0.muted = false
            }
        }
        applyVolume()
        return (config.volume, config.muted)
    }

    /// The scroll wheel over the window: turns the volume up or down. From silence, turning up unmutes.
    fileprivate func scrolled(by amount: Double) {
        guard hasSound, amount != 0 else { return }
        let config = config
        let now = config.muted ? 0 : config.volume
        let next = min(max(now + amount, 0), 1)
        guard next != now else { return }
        setVolume(next)
        videoView.volumeControl.showBriefly()
    }

    /// Applies the saved volume to whatever is playing, and shows it on the window's control.
    func applyVolume() {
        let config = config
        let volume = config.effectiveVolume
        videoView.volumeControl.update(volume: config.volume, muted: config.muted)
        videoView.setSoundAvailable(hasSound)
        player?.volume = Float(config.volume)
        player?.isMuted = config.muted
        guard youtubeMode == "內嵌播放器", let webView else { return }
        // The embedded player takes commands as messages posted to its frame.
        let commands = volume == 0
            ? #"[["mute",[]]]"#
            : #"[["unMute",[]],["setVolume",[\#(Int(volume * 100))]]]"#
        webView.evaluateJavaScript("""
        (function(){var f=document.querySelector('iframe');if(!f)return;
        \(commands).forEach(function(c){f.contentWindow.postMessage(JSON.stringify({event:'command',func:c[0],args:c[1]}),'*');});})()
        """)
    }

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

    private func currentScreen() -> NSScreen {
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? panel.screen ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func savePosition() {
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
    private func freePosition(for size: CGSize, on screen: NSScreen) -> StickyPosition {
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

    @objc private func screensChanged() {
        restorePosition()
        updatePreferredResolution()
    }

    /// yt-dlp was installed or updated: a YouTube window stuck on the fallback gets another try.
    @objc private func ytdlpChanged() {
        // A paused window stays paused; it looks the stream up afresh when it is played again.
        guard panel.isVisible, isYouTube, player == nil, !isPaused else { return }
        reconnect()
    }

    @objc private func displayWentToSleep() {
        stream.pause()
        player?.pause()
    }

    @objc private func displayWokeUp() {
        // What the user paused stays paused.
        guard panel.isVisible, !isPaused else { return }
        stream.resumeIfPaused()
        if player != nil {
            // A live stream is far behind after a sleep; start over at the live edge.
            startSource()
        }
    }

    // MARK: - Double-click

    /// Opens the window to pick a stream in.
    func showPicker() {
        let model = picker.model
        model.onPick = { [weak self] key in
            self?.select(key)
            self?.picker.close()
        }
        model.onRefresh = channel == nil ? nil : { [weak self] in
            guard let self else { return }
            model.refreshing = true
            self.loadChannels { [weak self] in
                model.refreshing = false
                self?.playIfIdle()
            }
        }
        model.choices = choices
        model.current = currentKey
        picker.show(title: "\(config.name) — 選擇串流")
    }

    /// What a double-click does. A YouTube window with nothing to open set up opens the
    /// video's page: in the chosen app if there is one, otherwise in the default browser.
    private var doubleClickAction: DoubleClickAction {
        var action = config.doubleClick
        if action.argument.trimmingCharacters(in: .whitespaces).isEmpty, case .youtube(_, let page) = current.source {
            action.argument = page.absoluteString
        }
        return action
    }

    fileprivate func doubleClicked() {
        let config = config
        // A window with several streams opens the picker, unless the user set up something else.
        if hasChoices, config.doubleClick.isEmpty {
            return showPicker()
        }
        let action = doubleClickAction
        guard !action.isEmpty else { return }
        if action.confirm == true {
            let alert = NSAlert()
            alert.messageText = "要執行「\(config.name)」的雙擊動作嗎？"
            alert.informativeText = action.explanation
            alert.addButton(withTitle: "執行")
            alert.addButton(withTitle: "取消")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else {
                log("[\(config.name)] 雙擊：使用者取消")
                return
            }
        }
        log("[\(config.name)] 雙擊：\(action.summary)")
        action.run { message in
            log("[\(config.name)] 雙擊動作失敗：\(message)")
        }
    }

    // MARK: - Dragging

    fileprivate func dragBegan() {
        dragStart = (NSEvent.mouseLocation, panel.frame.origin)
        dragMoved = false
    }

    fileprivate func dragContinued(with event: NSEvent) {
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
    fileprivate func dragEnded() -> Bool {
        overlay.hide()
        dragStart = nil
        guard dragMoved else { return false }
        savePosition()
        return true
    }
}

/// Shows the video with rounded corners, a status message on top, and handles dragging.
final class VideoView: NSView {
    weak var controller: PlayerWindowController?
    private let displayLayer: AVSampleBufferDisplayLayer
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let infoBackground = NSView()
    /// The speaker button in the top right corner. Shown while the mouse is over a window that has sound.
    let volumeControl = VolumeOverlay()
    /// The pause button in the top left corner. Shown while the mouse is over the window, and
    /// all the time while paused, so a still picture is not mistaken for a live one.
    private let pauseButton = NSButton()
    /// The round backing of the pause button. A plain view, because a button's own layer is not reliably square.
    private let pauseBacking = NSView()
    var onTogglePause: (() -> Void)?
    private var pauseAvailable = false
    private var isPaused = false
    private var soundAvailable = false
    private var mouseInside = false
    private var webView: NSView?
    private var playerLayer: CALayer?
    private var posterLayer: CALayer?
    private var message: String?
    private var status: StreamController.Status = .needsSetup

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        super.init(frame: .zero)
        wantsLayer = true
        guard let layer else { return }
        layer.cornerRadius = PlayerWindowController.cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.borderWidth = 0.5
        layer.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        layer.addSublayer(displayLayer)

        statusLabel.alignment = .center
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = NSColor.white.withAlphaComponent(0.75)
        statusLabel.maximumNumberOfLines = 4
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        ])

        // The stream details, in the bottom left corner.
        infoBackground.wantsLayer = true
        infoBackground.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        infoBackground.layer?.cornerRadius = 6
        infoBackground.isHidden = true
        infoBackground.translatesAutoresizingMaskIntoConstraints = false
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        infoLabel.textColor = .white
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        infoBackground.addSubview(infoLabel)
        addSubview(infoBackground)
        NSLayoutConstraint.activate([
            infoBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            infoBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            infoBackground.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9),
            infoLabel.leadingAnchor.constraint(equalTo: infoBackground.leadingAnchor, constant: 6),
            infoLabel.trailingAnchor.constraint(equalTo: infoBackground.trailingAnchor, constant: -6),
            infoLabel.topAnchor.constraint(equalTo: infoBackground.topAnchor, constant: 3),
            infoLabel.bottomAnchor.constraint(equalTo: infoBackground.bottomAnchor, constant: -3),
        ])
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pauseButton.isBordered = false
        pauseButton.imagePosition = .imageOnly
        pauseButton.imageScaling = .scaleNone
        pauseButton.contentTintColor = .white
        pauseButton.target = self
        pauseButton.action = #selector(pauseClicked)
        pauseButton.translatesAutoresizingMaskIntoConstraints = false
        pauseBacking.wantsLayer = true
        pauseBacking.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        pauseBacking.layer?.cornerRadius = 12
        pauseBacking.layer?.cornerCurve = .circular
        pauseBacking.layer?.masksToBounds = true
        pauseBacking.layer?.borderWidth = 0.5
        pauseBacking.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        pauseBacking.alphaValue = 0
        pauseBacking.translatesAutoresizingMaskIntoConstraints = false
        pauseBacking.addSubview(pauseButton)
        addSubview(pauseBacking)
        NSLayoutConstraint.activate([
            pauseBacking.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            pauseBacking.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            pauseBacking.widthAnchor.constraint(equalToConstant: 24),
            pauseBacking.heightAnchor.constraint(equalToConstant: 24),
            pauseButton.centerXAnchor.constraint(equalTo: pauseBacking.centerXAnchor),
            pauseButton.centerYAnchor.constraint(equalTo: pauseBacking.centerYAnchor),
            pauseButton.widthAnchor.constraint(equalToConstant: 24),
            pauseButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        setPause(available: false, paused: false)

        volumeControl.alphaValue = 0
        addSubview(volumeControl)
        NSLayoutConstraint.activate([
            volumeControl.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            volumeControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Shows a web view instead of the camera picture, or goes back to the camera with nil.
    func setWebView(_ view: NSView?) {
        guard view !== webView else { return }
        webView?.removeFromSuperview()
        webView = view
        if let view {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view, positioned: .below, relativeTo: statusLabel)
        }
        refresh()
    }

    /// Shows the system player's picture instead of the camera picture, or removes it with nil.
    func setPlayerLayer(_ newLayer: CALayer?) {
        guard newLayer !== playerLayer else { return }
        playerLayer?.removeFromSuperlayer()
        playerLayer = newLayer
        if let newLayer, let layer {
            newLayer.frame = bounds
            layer.insertSublayer(newLayer, above: displayLayer)
        }
        refresh()
    }

    /// Shows a still picture in place of the video, for a window that started paused. Nil removes it.
    func setPoster(_ image: CGImage?) {
        if let image {
            let poster = posterLayer ?? CALayer()
            poster.contents = image
            poster.contentsGravity = displayLayer.videoGravity == .resizeAspectFill ? .resizeAspectFill : .resizeAspect
            poster.masksToBounds = true
            poster.frame = bounds
            if posterLayer == nil {
                layer?.insertSublayer(poster, above: displayLayer)
                posterLayer = poster
            }
        } else {
            posterLayer?.removeFromSuperlayer()
            posterLayer = nil
        }
        refresh()
    }

    /// Shows a message in place of the camera status, for sources that are not cameras. Nil removes it.
    func showMessage(_ text: String?) {
        message = text
        refresh()
    }

    // Clicks never reach the web page: the whole window is a drag handle, like the camera view.
    // The volume control is the one exception.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if volumeControl.alphaValue > 0, hit === volumeControl || hit.isDescendant(of: volumeControl) {
            return hit
        }
        if pauseBacking.alphaValue > 0, hit === pauseButton || hit === pauseBacking {
            return pauseButton
        }
        return self
    }

    @objc private func pauseClicked() {
        onTogglePause?()
    }

    /// Says whether what is playing can be paused, and whether it is.
    func setPause(available: Bool, paused: Bool) {
        pauseAvailable = available
        isPaused = paused
        pauseButton.image = NSImage(
            systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: paused ? "播放" : "暫停"
        )?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        pauseButton.toolTip = paused ? "播放（跳到最新）" : "暫停"
        updateVolumeControl()
    }

    /// Shows a line of stream details in the corner, or hides it when given nil.
    func showInfo(_ text: String?) {
        infoLabel.stringValue = text ?? ""
        infoBackground.isHidden = text == nil
    }

    /// Says whether what is playing has sound, which decides whether the volume control can appear.
    func setSoundAvailable(_ available: Bool) {
        soundAvailable = available
        // For screenshots: show the control as if the mouse were over the window.
        if available, let mode = ProcessInfo.processInfo.environment["PORTHOLE_SHOW_VOLUME"] {
            mouseInside = true
            if mode == "expanded" {
                volumeControl.expandForScreenshot()
            }
        }
        updateVolumeControl()
    }

    private func updateVolumeControl() {
        let visible = soundAvailable && mouseInside
        if !visible {
            volumeControl.collapse()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            volumeControl.animator().alphaValue = visible ? 1 : 0
            pauseBacking.animator().alphaValue = pauseAvailable && (mouseInside || isPaused) ? 1 : 0
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        mouseInside = true
        updateVolumeControl()
    }

    override func mouseExited(with event: NSEvent) {
        // While the slider is being dragged the mouse may wander outside; stay until it is released.
        guard NSEvent.pressedMouseButtons == 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let window = self.window else { return }
                if !self.bounds.contains(self.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                    self.mouseExited(with: event)
                }
            }
            return
        }
        mouseInside = false
        updateVolumeControl()
    }

    func show(_ status: StreamController.Status) {
        self.status = status
        refresh()
    }

    private func refresh() {
        let otherContent = webView != nil || playerLayer != nil || posterLayer != nil
        displayLayer.isHidden = otherContent || message != nil
        if let message {
            statusLabel.stringValue = message
            statusLabel.isHidden = false
            return
        }
        guard !otherContent else {
            statusLabel.isHidden = true
            return
        }
        switch status {
        case .needsSetup:
            statusLabel.stringValue = "尚未設定網址\n按右鍵選「設定此視窗…」"
        case .connecting:
            statusLabel.stringValue = "連線中…"
        case .playing:
            statusLabel.stringValue = ""
        case .paused:
            statusLabel.stringValue = "已暫停"
        case .retrying(let message):
            statusLabel.stringValue = message + "\n稍後自動重試"
        }
        statusLabel.isHidden = status == .playing
        // Dim the last frame while there is no live picture.
        displayLayer.opacity = status == .playing ? 1 : 0.35
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        playerLayer?.frame = bounds
        posterLayer?.frame = bounds
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        // A trackpad reports many small steps, a wheel a few big ones.
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 400 : event.scrollingDeltaY / 20
        controller?.scrolled(by: Double(step))
    }

    override func mouseDown(with event: NSEvent) {
        controller?.dragBegan()
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.dragContinued(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let moved = controller?.dragEnded() ?? false
        if !moved, event.clickCount == 2 {
            controller?.doubleClicked()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.makeMenu?()
    }
}
