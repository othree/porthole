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
    func scrolled(by amount: Double) {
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
        guard youtubeMode == .embedded, let webView else { return }
        // The embedded player takes commands as messages posted to its frame.
        let commands = volume == 0
            ? #"[["mute",[]]]"#
            : #"[["unMute",[]],["setVolume",[\#(Int(volume * 100))]]]"#
        webView.evaluateJavaScript("""
        (function(){var f=document.querySelector('iframe');if(!f)return;
        \(commands).forEach(function(c){f.contentWindow.postMessage(JSON.stringify({event:'command',func:c[0],args:c[1]}),'*');});})()
        """)
    }
}
