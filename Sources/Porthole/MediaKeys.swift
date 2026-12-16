import AppKit
import MediaPlayer

/// The keyboard's play/pause, next and previous keys, which macOS sends to the app shown as
/// Now Playing. Porthole takes that place only while one of its windows plays with sound on,
/// so the keys stay with Music, a browser and the like while the windows are silent.
final class MediaKeys {
    /// The windows to choose from. Set by the app.
    var windows: () -> [PlayerWindowController] = { [] }

    private weak var window: PlayerWindowController?
    private var shown: [String: AnyHashable] = [:]
    private var shownState: MPNowPlayingPlaybackState = .stopped

    init() {
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.run { $0.togglePause() } ?? .noActionableNowPlayingItem }
        center.playCommand.addTarget { [weak self] _ in self?.run { if $0.userPaused { $0.togglePause() } } ?? .noActionableNowPlayingItem }
        center.pauseCommand.addTarget { [weak self] _ in self?.run { if !$0.userPaused { $0.togglePause() } } ?? .noActionableNowPlayingItem }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.run { $0.step(by: 1) } ?? .noActionableNowPlayingItem }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.run { $0.step(by: -1) } ?? .noActionableNowPlayingItem }
        setEnabled(false, steps: false)
    }

    private func run(_ action: (PlayerWindowController) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let window else { return .noActionableNowPlayingItem }
        log("[\(window.config.name)] 多媒體鍵")
        action(window)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.update() }
        return .success
    }

    /// Picks the window the keys go to, and tells the system what it plays. Called often.
    func update() {
        let all = windows()
        // A window keeps the keys while its sound is on, also when they paused it.
        if let current = window, !(all.contains { $0 === current } && current.holdsMediaKeys) {
            window = nil
        }
        if window == nil {
            window = all.first { $0.isAudible && !$0.userPaused && $0.isVisible }
        }
        guard let window else { return release() }
        let info: [String: AnyHashable] = [
            MPMediaItemPropertyTitle: window.nowPlayingTitle,
            MPMediaItemPropertyArtist: window.config.name.isEmpty ? "Porthole" : window.config.name,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: window.userPaused ? 0.0 : 1.0,
        ]
        let state: MPNowPlayingPlaybackState = window.userPaused ? .paused : .playing
        setEnabled(true, steps: window.choices.count > 1)
        guard info != shown || state != shownState else { return }
        if shownState == .stopped { log("[\(window.config.name)] 接收多媒體鍵") }
        shown = info
        shownState = state
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = state
    }

    private func release() {
        guard shownState != .stopped else { return }
        log("多媒體鍵還給其他 app")
        shown = [:]
        shownState = .stopped
        setEnabled(false, steps: false)
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    private func setEnabled(_ on: Bool, steps: Bool) {
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.isEnabled = on
        center.playCommand.isEnabled = on
        center.pauseCommand.isEnabled = on
        center.nextTrackCommand.isEnabled = on && steps
        center.previousTrackCommand.isEnabled = on && steps
    }
}

extension PlayerWindowController {
    /// Whether the keys stay with this window: its sound is on and it is playing, or paused by the user.
    var holdsMediaKeys: Bool {
        isVisible && !config.muted && (isAudible || userPaused)
    }

    var nowPlayingTitle: String {
        choices.first { $0.key == currentKey }?.title ?? (config.name.isEmpty ? "Porthole" : config.name)
    }

    /// Plays the next or the previous stream of a list or channel, going round.
    func step(by offset: Int) {
        guard choices.count > 1 else { return }
        let index = choices.firstIndex { $0.key == currentKey } ?? 0
        let next = choices[(index + offset + choices.count) % choices.count]
        if userPaused { setUserPaused(false) }
        select(next.key)
    }
}
