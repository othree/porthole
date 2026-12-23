import AVFoundation
import Foundation

/// Turns a player's volume up or down over a moment, so the sound fades instead of cutting
/// in or out when the window pauses, plays, mutes or unmutes.
final class VolumeFader {
    /// How long a whole fade takes.
    static let duration: TimeInterval = 0.35

    private var timer: Timer?
    private weak var player: AVPlayer?
    private var done: (() -> Void)?

    var isFading: Bool { timer != nil }
    /// Set while fading out for a pause: only playing again may stop that.
    private(set) var isPausing = false

    /// Fades `player` from its volume now to `target`. `done` runs when the fade ends,
    /// not when a later fade or `cancel` takes over.
    func fade(_ player: AVPlayer, to target: Float, pausing: Bool = false, done: (() -> Void)? = nil) {
        cancel()
        let start = player.volume
        guard Preferences.fadeSound, abs(start - target) > 0.001 else {
            player.volume = target
            done?()
            return
        }
        // Only while there is a fade: `finish` is what ends it.
        isPausing = pausing
        self.player = player
        self.done = done
        let began = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let player = self.player else { return self.finish() }
                let progress = min((ProcessInfo.processInfo.systemUptime - began) / Self.duration, 1)
                // Eased at both ends, which sounds smoother than a straight line.
                let eased = Float(progress * progress * (3 - 2 * progress))
                player.volume = start + (target - start) * eased
                if progress >= 1 { self.finish() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops a fade where it is, without running what was to follow it.
    func cancel() {
        timer?.invalidate()
        timer = nil
        player = nil
        done = nil
        isPausing = false
    }

    private func finish() {
        let done = done
        cancel()
        done?()
    }
}
