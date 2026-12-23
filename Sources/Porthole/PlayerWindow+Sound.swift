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

    /// Gives a window shown larger its sound, or puts back what was there before: its own mute
    /// setting is not touched, and a window that was heard in its group gets the sound back.
    func setHeardWhileLarge(_ on: Bool) {
        guard heardWhileLarge != on else { return }
        heardWhileLarge = on
        log(on ? L("[%@] 放大時有聲音", config.name) : L("[%@] 放大時的聲音結束", config.name))
        SoundFocus.shared.refresh()
        soundFocusChanged()
    }

    /// Whether turning the sound on now is only for as long as the window is shown larger: it was
    /// muted before, and is to be heard only while large. Muting and unmuting it meanwhile must
    /// not leave the sound on afterwards.
    private var unmutesOnlyWhileLarge: Bool {
        frameBeforeZoom != nil && config.unmuteWhenLarge && mutedWhenEnlarged && config.muted
    }

    /// Mutes or unmutes. A window that yielded its sound to another takes it back instead.
    /// Returns the new state.
    @discardableResult
    func toggleMute() -> (volume: Double, muted: Bool) {
        if hasYieldedSound {
            log(L("[%@] 要回聲音", config.name))
            SoundFocus.shared.take(self)
            return (config.volume, false)
        }
        // Heard only because it is shown larger: the speaker shows sound, so this silences it.
        if heardWhileLarge, config.muted {
            setHeardWhileLarge(false)
            return (config.volume, true)
        }
        if unmutesOnlyWhileLarge {
            setHeardWhileLarge(true)
            return (config.volume, false)
        }
        // Being shown larger must not keep a window heard that is being muted.
        if !config.muted { setHeardWhileLarge(false) }
        settings.update(id) { $0.muted.toggle() }
        if !config.muted { log(L("[%@] 開了聲音", config.name)) }
        soundSettingsChanged()
        return (config.volume, config.muted)
    }

    /// Mutes or unmutes, whatever the speaker shows: a window that yielded its sound is muted too.
    func setMuted(_ muted: Bool) {
        if muted { setHeardWhileLarge(false) }
        if !muted, unmutesOnlyWhileLarge { return setHeardWhileLarge(true) }
        guard config.muted != muted else { return }
        settings.update(id) { $0.muted = muted }
        if !muted { log(L("[%@] 開了聲音", config.name)) }
        soundSettingsChanged()
    }

    /// Sets the volume from a slider. Dragging to the bottom mutes and keeps the previous
    /// volume for the next unmute; anything above unmutes. Returns the new state.
    @discardableResult
    func setVolume(_ value: Double) -> (volume: Double, muted: Bool) {
        let wasMuted = config.muted
        if value < 0.03 {
            setHeardWhileLarge(false)
        } else if unmutesOnlyWhileLarge {
            setHeardWhileLarge(true)
        }
        // Heard only while shown larger: the volume changes, and it is muted again afterwards.
        let staysMuted = heardWhileLarge && wasMuted
        // Turning up a window that yielded its sound asks for it back.
        if value >= 0.03, hasYieldedSound { SoundFocus.shared.take(self) }
        settings.update(id, debounced: true) {
            if value < 0.03 {
                $0.muted = true
            } else {
                $0.volume = min(value, 1)
                $0.muted = staysMuted
            }
        }
        // Which way the sound came on, for when it was not meant to.
        if wasMuted, !config.muted { log(L("[%@] 調音量時開了聲音", config.name)) }
        soundSettingsChanged()
        return (config.volume, isMuted)
    }

    /// Brings the system player's sound to the saved volume, or to silence. Coming on or going
    /// off fades; a change of volume while the sound is on, from the slider or the wheel, does not.
    private func fadeSound(of player: AVPlayer, silent: Bool) {
        // On its way to a pause: left to finish.
        if fader.isPausing { return }
        let target = Float(config.volume)
        if silent {
            guard !player.isMuted else { return }
            fader.fade(player, to: 0) { [weak player] in
                player?.isMuted = true
                player?.volume = target
            }
        } else if player.isMuted {
            player.volume = 0
            player.isMuted = false
            fader.fade(player, to: target)
        } else if fader.isFading {
            fader.fade(player, to: target)
        } else {
            player.volume = target
        }
    }

    /// Plays the system player again, its sound fading in.
    func playFadingIn(_ player: AVPlayer) {
        fader.cancel()
        player.isMuted = true
        player.play()
        applyVolume()
    }

    /// The scroll wheel over the window: turns the volume up or down. From silence, turning up unmutes.
    func scrolled(by amount: Double) {
        guard hasSound, amount != 0 else { return }
        let config = config
        let now = isSilent ? 0 : config.volume
        let next = min(max(now + amount, 0), 1)
        guard next != now else { return }
        setVolume(next)
        videoView.volumeControl.showBriefly()
    }

    /// Call after the saved volume or mute changed, by whatever route: the window's control,
    /// the scroll wheel, a menu or the settings. Turning the sound on takes it from the window
    /// heard; besides applying it, a window that cannot be seen starts playing when its sound
    /// came on and pauses when it fell silent.
    func soundSettingsChanged() {
        let on = !config.muted
        defer { soundWasOn = on }
        if on, !soundWasOn {
            SoundFocus.shared.take(self)
        } else {
            SoundFocus.shared.refresh()
        }
        applyVolume()
        soundChangedWhileHidden()
    }

    /// Applies the saved volume to whatever is playing, and shows it on the window's control.
    func applyVolume() {
        let config = config
        let muted = isSilent && !listening
        let volume = muted ? 0 : config.volume
        videoView.volumeControl.update(volume: config.volume, muted: isMuted, yielded: hasYieldedSound)
        videoView.setSoundAvailable(hasSound)
        if let player { fadeSound(of: player, silent: muted || firstPlayObservation != nil) }
        guard youtubeMode == .embedded, webView != nil else { return }
        let commands = volume == 0
            ? #"[["mute",[]]]"#
            : #"[["unMute",[]],["setVolume",[\#(Int(volume * 100))]]]"#
        postToEmbeddedPlayer(commands)
    }
}
