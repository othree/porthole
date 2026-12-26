import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

/// How a YouTube stream is being shown.
enum YouTubeMode {
    /// Found by yt-dlp and played by the system player.
    case native
    /// YouTube's embedded player in a web view, the fallback.
    case embedded
    /// The YouTube page itself, for an address that cannot be embedded.
    case page

    var title: String {
        switch self {
        case .native: L("系統播放器")
        case .embedded: L("內嵌播放器")
        case .page: L("網頁##in-sentence")
        }
    }
}

/// Holds what a window is playing, where the camera client can read it.
final class CurrentSource {
    var source: StreamSource = .empty
}

/// The video window: a borderless, rounded panel that looks like a desktop widget.
final class PlayerWindowController: NSObject, WKNavigationDelegate {
    static let cornerRadius: CGFloat = 22
    static let snapThreshold: CGFloat = 14

    let id: UUID
    let stream: StreamController
    /// Builds the context menu shown on right-click.
    var makeMenu: (() -> NSMenu)?
    /// Frames of the other video windows, so a new window does not open on top of one.
    var otherFrames: (() -> [CGRect])?

    let settings: SettingsStore
    var spec: GridSpec { WidgetGrid.shared.spec }
    let panel: PlayerPanel
    let videoView: VideoView
    let overlay = GridOverlayController()
    var dragStart: (mouse: CGPoint, origin: CGPoint)?
    var dragMoved = false
    /// Pressed with ⌘ or ⌥ down: the press only moves the window, and is no click or hold.
    var onlyMoving = false
    /// Waiting to see whether a press is a hold.
    var zoomTimer: DispatchWorkItem?
    /// A hold's action ran during the current press.
    var holdActive = false
    /// A single click waiting to see whether a second one follows.
    var pendingClick: DispatchWorkItem?
    /// The sound plays while the button is held, whatever the mute setting.
    var listening = false
    /// Heard because it is shown larger, whatever the saved mute setting; muting it by hand ends this.
    var heardWhileLarge = false
    /// Whether the window was muted when it was enlarged, and so is to be muted again afterwards.
    var mutedWhenEnlarged = false
    /// While the window is shown larger: the frame to go back to.
    var frameBeforeZoom: CGRect? {
        didSet {
            if (oldValue == nil) != (frameBeforeZoom == nil) {
                Self.enlargedWindows += frameBeforeZoom == nil ? -1 : 1
                if frameBeforeZoom != nil { mutedWhenEnlarged = config.muted }
                setHeardWhileLarge(frameBeforeZoom != nil && config.unmuteWhenLarge)
            }
        }
    }
    /// How many windows are held enlarged right now.
    static var enlargedWindows = 0
    /// Of those, the ones that stay enlarged until told otherwise.
    static var stayingEnlarged = 0
    /// The frame the window is on its way to, while it is changing size.
    var targetFrame: CGRect?
    /// Present while the window shows a web page or YouTube's embedded player.
    var webView: WKWebView?
    /// Present while a YouTube stream found by yt-dlp is playing in the system player.
    var player: AVPlayer?
    /// Fades the system player's sound in and out.
    let fader = VolumeFader()
    /// Present from a new system player's start until it first plays: its sound fades in then.
    var firstPlayObservation: NSKeyValueObservation?
    var playerLayer: AVPlayerLayer?
    var itemObservation: NSKeyValueObservation?
    var failureObserver: NSObjectProtocol?
    /// Bumped whenever the source is (re)started, so a late yt-dlp answer for an older start is ignored.
    var sourceGeneration = 0
    /// How often in a row the system player failed; after two, YouTube falls back to the embedded player.
    var nativeFailures = 0
    /// How YouTube is being shown, for the debug window.
    var youtubeMode: YouTubeMode?

    typealias Choice = StreamChoice

    /// The window to pick a stream in, with cover images.
    let picker = StreamPickerWindow()

    /// What is playing now. The camera client reads its address from here.
    let current = CurrentSource()
    /// The streams to choose from, when the address is a YouTube channel or a list.
    var choices: [Choice] = [] {
        didSet { picker.model.choices = choices }
    }
    var currentKey: String? {
        didSet { picker.model.current = currentKey }
    }
    /// What the address field lists, before channels are turned into their streams.
    var entries: [StreamPlan.Entry] = []
    /// The YouTube channels among the entries.
    var channels: [StreamPlan.Channel] { entries.compactMap(\.channel) }
    /// Non-nil when there is at least one channel.
    var channel: [StreamPlan.Channel]? { channels.isEmpty ? nil : channels }
    /// Each channel's live streams as last fetched, by the address of its list.
    var channelLists: [String: SavedChannel] = [:]
    /// When the oldest of the channel lists was fetched; nil while one is missing.
    var choicesLoaded: Date? {
        let dates = channels.map { channelLists[$0.streams.absoluteString]?.loaded }
        return dates.contains(nil) ? nil : dates.compactMap { $0 }.min()
    }
    /// Set to fetch the lists again at the next start, whatever their age.
    var listsAreStale = false
    /// In list-file mode: the file the list comes from.
    var listFile: URL?
    /// Refreshes a channel's list, and retries when nothing was playable.
    var listTimer: Timer?
    /// How many streams in a row turned out to be over or unplayable.
    var skipped = 0
    /// Nothing is playable at the moment; the timer tries again.
    var idle = false
    var endObserver: NSObjectProtocol?
    var infoTimer: Timer?
    /// The user paused this window. It stays paused until they press play, even across a sleep.
    var userPaused = false {
        didSet { if userPaused != oldValue { applyShowInfo() } }
    }
    var pausedAt: Date?
    /// Paused by the app because the window cannot be seen. Ends by itself when it can.
    var autoPaused = false {
        didSet { if autoPaused != oldValue { applyShowInfo() } }
    }
    var hideCheck: DispatchWorkItem?
    /// Stopped for want of a network; the network's return starts it again.
    var waitingForNetwork = false
    /// The web page failed to load, or its process ended.
    var webLoadFailed = false
    var webRetryDelay: TimeInterval = 30
    /// The next try of a page that failed, so failures close together do not pile up tries.
    var webRetry: DispatchWorkItem?
    /// Behind another app's full-screen window for now, though kept on top otherwise.
    var steppedAside = false
    /// The picture shown, for a picture source, and keeping it up to date.
    var stillImage: StillImageView?
    var imageTimer: Timer?
    /// When the next picture of a slideshow is due.
    var slideTimer: Timer?
    /// When the picture's file was last changed, as read; when the picture was last asked for.
    var imageStamp: Date?
    var imageLoadedAt: TimeInterval?
    /// Set by reconnecting: the picture is downloaded again even when a copy is kept.
    var imageForceFetch = false
    /// Whether the sound was on at the last change, to tell when it comes on.
    var soundWasOn = false
    /// Why a window that is not hidden is put away for now. Unlike hiding it, this is not saved.
    var concealments: Set<Concealment> = []
    /// Puts the window back after `zoom(to:for:)`.
    var zoomEnd: DispatchWorkItem?
    /// Enlarged until told otherwise, rather than for a while.
    var zoomStays = false {
        didSet {
            guard oldValue != zoomStays else { return }
            Self.stayingEnlarged += zoomStays ? 1 : -1
            // The windows under it, left playing for a short look, get their ordinary check.
            if zoomStays { NotificationCenter.default.post(name: Self.zoomEnded, object: nil) }
        }
    }
    /// The pulsing frame drawn when the window's camera sees something, and when it goes.
    var flashLayer: CALayer?
    var flashEnd: DispatchWorkItem?
    var stallTimer: Timer?
    /// On the uptime clock: since when the system player has waited for data.
    var stalledSince: TimeInterval?
    /// On the uptime clock: since when the window has been on YouTube's embedded player.
    var fallbackSince: TimeInterval?
    /// Set while a stream address remembered from an earlier lookup is being tried.
    var rememberedPage: URL?
    /// The picture kept from the last run, shown while the stream is connected to again.
    var launchPoster: CGImage?
    var launchPosterLoaded = false
    var launchPosterShown = false
    /// Why the screen cannot be seen right now: it is off, locked, showing the screen saver,
    /// or the Mac is asleep. Empty while it can be seen.
    var darkReasons: Set<DarkReason> = []
    /// Bumped when the window's address is read afresh, so a channel listing asked for
    /// under the old address is ignored when it comes back.
    var listGeneration = 0
    /// Set while starting a window that was paused when the app last quit.
    var startPaused = false
    /// Gives access to the picture being shown, for the poster of a paused window.
    /// Not playing, for either reason.
    var isPaused: Bool { userPaused || autoPaused || schedulePaused }
    /// Paused because the window's play times are over. Not kept across a restart: the
    /// schedule says it again.
    /// Played by hand outside the play times: stays playing until the times next come round and end.
    var playedOutsideTimes = false
    var schedulePaused = false {
        didSet { if schedulePaused != oldValue { applyShowInfo() } }
    }
    /// Whether the system player is showing a live broadcast rather than a video.
    var nativeIsLive = false
    /// After this long a pause, playing again looks the stream up afresh instead of trusting the old address.
    /// `PORTHOLE_TRUSTED_PAUSE` overrides it, for testing.
    static let trustedPause: TimeInterval =
        TestHooks.value("PORTHOLE_TRUSTED_PAUSE").flatMap(Double.init) ?? 60
    /// Titles looked up for list entries that have no name.
    var fetchedTitles: [String: String] = [:]
    /// The entries whose titles are being looked up now.
    var titlesLoading: Set<String> = []
    /// A channel's list is refreshed this often, and when a stream ends.
    static let listRefreshInterval: TimeInterval = 600

    var inPlaylist: Bool { channel != nil || listFile != nil || !choices.isEmpty }

    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    /// The saved settings of this window. Falls back to defaults once the window was removed.
    var config: WindowConfig {
        settings.window(id) ?? WindowConfig(id: id, name: "")
    }

    init(id: UUID, settings: SettingsStore) {
        self.id = id
        self.settings = settings
        soundWasOn = !(settings.window(id)?.muted ?? true)
        let current = current
        stream = StreamController(
            name: { settings.window(id)?.name ?? "" },
            urls: { current.source.cameraURLs }
        )
        let size = WidgetGrid.shared.spec.size(settings.window(id)?.widgetSize ?? .medium)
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

        stream.onStatus = { [weak self] status in
            if status == .playing {
                self?.clearPoster()
            }
            self?.videoView.show(status)
        }
        videoView.show(stream.status)

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(ytdlpChanged), name: YTDLP.didChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(visibilityChanged), name: Self.zoomEnded, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(networkCameBack), name: NetworkWatch.cameBack, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(networkChanged), name: NetworkWatch.changed, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: panel
        )
        // Every way the screen stops being looked at, each with the notice that it is over.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(screenWentDark), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenCameBack), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenWentDark), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenCameBack), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenWentDark), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screenCameBack), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        let system = DistributedNotificationCenter.default()
        for (name, selector) in [
            (Self.screenLocked, #selector(screenWentDark)), (Self.screenUnlocked, #selector(screenCameBack)),
            (Self.screenSaverStarted, #selector(screenWentDark)), (Self.screenSaverStopped, #selector(screenCameBack)),
        ] {
            system.addObserver(self, selector: selector, name: name, object: nil)
        }
    }

    // MARK: - Visibility

    func show() {
        settings.update(id) { $0.hidden = false }
        // It comes out when what put it away has passed.
        guard concealments.isEmpty else { return }
        panel.orderFrontRegardless()
        // A window paused when the app last quit comes back paused.
        startPaused = config.paused
        // Outside its play times, it waits for them.
        if config.schedule?.pauses(at: Date()) == true, !schedulePaused {
            schedulePaused = true
            log(L("[%@] 不在播放時段（%@），等時段到了再播", config.name, config.schedule!.summary))
        }
        if darkReasons.isEmpty {
            darkReasons = Self.currentDarkReasons()
            if !darkReasons.isEmpty {
                log(L("[%@] 開始時螢幕看不到（%@），等螢幕回來再播", config.name, darkReasons.map(\.text).sorted().joined(separator: L("、"))))
            }
        }
        if !launchPosterLoaded {
            // The picture kept when the app last quit stands in, dimmed under the status
            // text, until the stream has a picture of its own. Read before anything is
            // started: starting removes the file of a window that is not paused.
            launchPosterLoaded = true
            if !startPaused, let poster = Poster.load(for: id) {
                launchPoster = poster
                launchPosterShown = true
                videoView.setPoster(poster)
            }
        }
        startSource()
        applyShowInfo()
    }

    func hide() {
        settings.update(id) { $0.hidden = true }
        putAway()
    }

    /// Takes the window off the screen and stops what it plays.
    func putAway() {
        defer { SoundFocus.shared.refresh() }
        cancelMouse()
        endFlash()
        webRetry?.cancel()
        imageTimer?.invalidate()
        imageTimer = nil
        panel.orderOut(nil)
        sourceGeneration += 1
        listTimer?.invalidate()
        listTimer = nil
        slideTimer?.invalidate()
        slideTimer = nil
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
        webRetryDelay = 30
        webRetry?.cancel()
        skipped = 0
        imageForceFetch = true
        // Fetch the channels' lists again, and look the stream up afresh.
        listsAreStale = true
        forgetRememberedStream()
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
    func startSource() {
        listTimer?.invalidate()
        listTimer = nil
        listGeneration += 1
        picker.model.refreshing = false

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
                return showIdle(L("讀不到清單檔案"), retryLater: true)
            }
            startList(list)
        }
    }

    /// Closes the window for good, when it was removed from the settings.
    func close() {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        cancelMouse()
        endFlash()
        webRetry?.cancel()
        stopImage()
        sourceGeneration += 1
        listGeneration += 1
        listTimer?.invalidate()
        infoTimer?.invalidate()
        overlay.hide()
        // Taking the web view out ends its page, and with it the web content process.
        videoView.setWebView(nil)
        webView = nil
        picker.close()
        Preferences.setChannelStreams(nil, for: id)
        Poster.remove(for: id)
        hideCheck?.cancel()
        stream.pause()
        stopNative()
        panel.orderOut(nil)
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
        picker.show(title: L("%@ — 選擇串流", config.name))
    }

    /// What a double-click does. A YouTube window with nothing to open set up opens the
    /// video's page: in the chosen app if there is one, otherwise in the default browser.
    var doubleClickAction: DoubleClickAction {
        var action = config.doubleClick
        if action.argument.trimmingCharacters(in: .whitespaces).isEmpty, case .youtube(_, let page) = current.source {
            action.argument = page.absoluteString
        }
        return action
    }

    func openAction() {
        let config = config
        // A window with several streams opens the picker, unless the user set up something else.
        if hasChoices, config.doubleClick.isEmpty {
            return showPicker()
        }
        let action = doubleClickAction
        guard !action.isEmpty else { return }
        if action.confirm == true {
            let alert = NSAlert()
            alert.messageText = action.question
            alert.addButton(withTitle: L("開啟##button"))
            alert.addButton(withTitle: L("取消"))
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else {
                log(L("[%@] 開啟：使用者取消", config.name))
                return
            }
        }
        log(L("[%@] 開啟：%@", config.name, action.summary))
        action.run { message in
            log(L("[%@] 開啟失敗：%@", config.name, message))
        }
    }


}
