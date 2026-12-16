import AppKit
import MediaPlayer

/// The keyboard's play/pause, next and previous keys, which macOS sends to the app shown as
/// Now Playing. Porthole takes that place only while one of its windows plays with sound on,
/// so the keys stay with Music, a browser and the like while the windows are silent.
///
/// Telling the system what plays makes it hand the keys over, so that is done only at moments
/// that are a start of playing: a window starting to play with sound, a pause or play, or a key
/// pressed for Porthole. A new title on its own is not told, so a stream moving on to the next
/// one does not take the keys back from an app that has them now.
final class MediaKeys {
    /// The windows to choose from. Set by the app.
    var windows: () -> [PlayerWindowController] = { [] }

    private weak var window: PlayerWindowController?
    private var shownState: MPNowPlayingPlaybackState = .stopped
    private var enabled: (on: Bool, steps: Bool)?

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
        log(L("[%@] 多媒體鍵", window.config.name))
        action(window)
        // The key was meant for Porthole, so what it plays now may be told.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.update(announce: true) }
        return .success
    }

    /// Picks the window the keys go to, and tells the system when it starts or stops playing.
    /// Called often; `announce` also tells a new title.
    func update(announce: Bool = false) {
        let all = windows()
        let before = window
        // A window keeps the keys while its sound is on, also when they paused it.
        if let current = window, !(all.contains { $0 === current } && current.holdsMediaKeys) {
            window = nil
        }
        // A paused window gives way to another that is playing with sound.
        if let current = window, current.userPaused,
           all.contains(where: { $0 !== current && $0.isAudible && !$0.userPaused && $0.isVisible }) {
            window = nil
        }
        if window == nil {
            window = all.first { $0.isAudible && !$0.userPaused && $0.isVisible }
        }
        guard let window else { return release() }
        let state: MPNowPlayingPlaybackState = window.userPaused ? .paused : .playing
        setEnabled(true, steps: window.choices.count > 1)
        guard announce || window !== before || state != shownState else { return }
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: window.nowPlayingTitle,
            MPMediaItemPropertyArtist: window.config.name.isEmpty ? "Porthole" : window.config.name,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: window.userPaused ? 0.0 : 1.0,
        ]
        if shownState == .stopped || window !== before { log(L("[%@] 接收多媒體鍵", window.config.name)) }
        shownState = state
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = state
    }

    private func release() {
        guard shownState != .stopped else { return }
        log(L("多媒體鍵還給其他 app"))
        shownState = .stopped
        setEnabled(false, steps: false)
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    private func setEnabled(_ on: Bool, steps: Bool) {
        guard enabled?.on != on || enabled?.steps != steps else { return }
        enabled = (on, steps)
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.isEnabled = on
        center.playCommand.isEnabled = on
        center.pauseCommand.isEnabled = on
        center.nextTrackCommand.isEnabled = on && steps
        center.previousTrackCommand.isEnabled = on && steps
    }
}

extension PlayerWindowController {
    /// Whether the keys stay with this window: shown with its sound on. A stream ending and the
    /// next one loading does not let go of them, so starting again is not a new start to announce.
    var holdsMediaKeys: Bool {
        isVisible && !config.muted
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
