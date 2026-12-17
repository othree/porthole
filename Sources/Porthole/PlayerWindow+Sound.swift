import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

// Volume and mute.

extension PlayerWindowController {
    // MARK: - Volume

    /// Whether the window is playing something whose volume can be set.
    var hasSound: Bool {
        player != nil || youtubeMode == .embedded
    }

    /// Mutes or unmutes. Returns the new state.
    @discardableResult
    func toggleMute() -> (volume: Double, muted: Bool) {
        settings.update(id) { $0.muted.toggle() }
        if !config.muted { log(L("[%@] 開了聲音", config.name)) }
        soundSettingsChanged()
        return (config.volume, config.muted)
    }

    /// Sets the volume from a slider. Dragging to the bottom mutes and keeps the previous
    /// volume for the next unmute; anything above unmutes. Returns the new state.
    @discardableResult
    func setVolume(_ value: Double) -> (volume: Double, muted: Bool) {
        let wasMuted = config.muted
        settings.update(id) {
            if value < 0.03 {
                $0.muted = true
            } else {
                $0.volume = min(value, 1)
                $0.muted = false
            }
        }
        // Which way the sound came on, for when it was not meant to.
        if wasMuted, !config.muted { log(L("[%@] 調音量時開了聲音", config.name)) }
        soundSettingsChanged()
        return (config.volume, config.muted)
    }

    /// The scroll wheel over the window: turns the volume up or down. From silence, turning up unmutes.
    func scrolled(by amount: Double) {
        guard hasSound, amount != 0 else { return }
        let config = config
        let now = config.muted ? 0 : config.volume
        let next = min(max(now + amount, 0), 1)
        guard next != now else { return }
        setVolume(next)
        videoView.volumeControl.showBriefly()
    }

    /// Call after the saved volume or mute changed, by whatever route: the window's control,
    /// the scroll wheel, a menu or the settings. Besides applying it, a window that cannot be
    /// seen starts playing when its sound came on and pauses when it fell silent.
    func soundSettingsChanged() {
        applyVolume()
        soundChangedWhileHidden()
        let on = !config.muted
        defer { soundWasOn = on }
        if on, !soundWasOn {
            NotificationCenter.default.post(name: Self.soundTurnedOn, object: self)
        }
    }

    /// Sound starts or comes back with playing, not only with unmuting: a window whose sound was
    /// turned on while it was paused or still loading claims it as it plays, so the others go quiet.
    func claimSound() {
        guard !config.muted else { return }
        NotificationCenter.default.post(name: Self.soundTurnedOn, object: self)
    }

    /// Applies the saved volume to whatever is playing, and shows it on the window's control.
    func applyVolume() {
        let config = config
        let muted = config.muted && !listening
        let volume = muted ? 0 : config.volume
        videoView.volumeControl.update(volume: config.volume, muted: config.muted)
        videoView.setSoundAvailable(hasSound)
        player?.volume = Float(config.volume)
        player?.isMuted = muted
        guard youtubeMode == .embedded, webView != nil else { return }
        let commands = volume == 0
            ? #"[["mute",[]]]"#
            : #"[["unMute",[]],["setVolume",[\#(Int(volume * 100))]]]"#
        postToEmbeddedPlayer(commands)
    }
}
