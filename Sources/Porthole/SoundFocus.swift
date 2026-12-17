import AppKit

/// Which window is heard, when only one may be at a time.
///
/// Muting is the person's own choice, and nothing here changes it. A window whose sound is on but
/// is not the one heard has yielded its sound for now: it plays silently, and gets its sound back
/// when the one heard stops, as long as it is still playing. Nothing about yielding is saved.
///
/// What decides is the order the windows last took the sound in, most recent first: playing a window,
/// turning its sound on or clicking its yielded speaker takes the sound, and moves it to the front.
/// The window heard is the first in that order that has its sound on and is playing.
final class SoundFocus {
    static let shared = SoundFocus()

    /// The windows, in the order of the settings.
    var windows: () -> [PlayerWindowController] = { [] }
    /// Whether only one window may be heard.
    var enabled: () -> Bool = { true }

    /// The window heard now, if any.
    private(set) var heard: UUID?
    private var order: [UUID] = Preferences.soundOrder
    private var refreshing = false
    private var again = false
    private var quiet = 0

    /// The window becomes the one heard, ahead of the others.
    func take(_ window: PlayerWindowController) {
        guard quiet == 0 else { return refresh() }
        if order.first != window.id {
            order.removeAll { $0 == window.id }
            order.insert(window.id, at: 0)
            Preferences.soundOrder = order
        }
        refresh()
    }

    /// Runs `body` without anything in it taking the sound, such as turning every window's sound on at once.
    func withoutTaking(_ body: () -> Void) {
        quiet += 1
        body()
        quiet -= 1
        refresh()
    }

    /// Whether the window has its sound on but another window is heard.
    func hasYielded(_ window: PlayerWindowController) -> Bool {
        guard enabled(), let heard, heard != window.id else { return false }
        // A paused window is not giving anything up: playing it takes the sound anyway.
        return window.wantsSound && !window.userPaused && !window.schedulePaused
    }

    /// Works out again which window is heard, after anything that may change it: playing, pausing,
    /// muting, showing, hiding or closing a window.
    func refresh() {
        if refreshing {
            again = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        var rounds = 0
        repeat {
            again = false
            rounds += 1
            let all = windows()
            let next = enabled() ? Self.choose(all.map { ($0.id, $0.canBeHeard) }, order: order) : nil
            guard next != heard else { continue }
            let before = all.first { $0.id == heard }
            heard = next
            if let window = all.first(where: { $0.id == next }) {
                if let before, before.canBeHeard {
                    log(L("[%@] 讓出聲音給「%@」", before.config.name, window.config.name))
                }
                log(L("[%@] 拿到聲音", window.config.name))
            }
            // Each window applies its own share: the one heard plays aloud, the others quietly.
            all.forEach { $0.soundFocusChanged() }
        } while again && rounds < 4
    }

    /// The window heard, of windows given in the settings' order with whether each could be heard:
    /// the first that could, by the order they took the sound in, the others after in the settings' order.
    static func choose(_ windows: [(id: UUID, canBeHeard: Bool)], order: [UUID]) -> UUID? {
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return windows.enumerated()
            .filter { $0.element.canBeHeard }
            .min { (rank[$0.element.id] ?? order.count + $0.offset) < (rank[$1.element.id] ?? order.count + $1.offset) }?
            .element.id
    }
}

extension PlayerWindowController {
    /// Whether the window's sound is on, by the person's choice, and it is a window that has sound.
    var wantsSound: Bool {
        !config.muted && (hasSound || isYouTube)
    }

    /// Whether the window could be the one heard: its sound is on and it is playing, or would be
    /// if it could be seen.
    var canBeHeard: Bool {
        wantsSound && !userPaused && !schedulePaused && isVisible
    }

    /// Whether the window has its sound on but plays silently, as another is heard.
    var hasYieldedSound: Bool {
        SoundFocus.shared.hasYielded(self)
    }

    /// Whether nothing is to be heard from the window: muted, or yielded to another.
    var isSilent: Bool {
        config.muted || hasYieldedSound
    }

    /// The window heard changed: plays aloud or quietly to match, and a window that cannot be seen
    /// pauses when it fell silent or plays when it got the sound.
    func soundFocusChanged() {
        applyVolume()
        soundChangedWhileHidden()
    }
}
