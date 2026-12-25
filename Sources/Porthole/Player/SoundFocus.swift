import AppKit

/// Windows put together, so that only one of them plays, or only one is heard, at a time.
struct WindowGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Playing one window pauses the others in the group, and they stay paused.
    var onePlaying = true
    /// Only one window in the group is heard; the others yield their sound for now.
    var oneSound = true

    init(id: UUID = UUID(), name: String, onePlaying: Bool = true, oneSound: Bool = true) {
        self.id = id
        self.name = name
        self.onePlaying = onePlaying
        self.oneSound = oneSound
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        onePlaying = try values.decodeIfPresent(Bool.self, forKey: .onePlaying) ?? true
        oneSound = try values.decodeIfPresent(Bool.self, forKey: .oneSound) ?? true
    }
}

/// Which window is heard, and which plays, where only one may at a time.
///
/// Each group of windows keeps its own rules, and the windows in no group count as one group of
/// their own, heard one at a time when the general option says so. Groups do not affect each other:
/// two groups may each have a window heard.
///
/// Sound: muting is the person's own choice, and nothing here changes it. A window whose sound is
/// on but is not the one heard in its group has yielded its sound for now: it plays silently, and
/// gets its sound back when the one heard stops, as long as it is still playing. Nothing about
/// yielding is saved. What decides is the order the windows last took the sound in, most recent
/// first: playing a window, turning its sound on or clicking its yielded speaker takes the sound.
///
/// Playing: in a group where only one may play, playing a window pauses the others in it, as if
/// the person had paused them, so they stay paused until played again.
final class SoundFocus {
    static let shared = SoundFocus()

    /// The windows, in the order of the settings.
    var windows: () -> [PlayerWindowController] = { [] }
    /// Whether only one of the windows in no group may be heard.
    var enabled: () -> Bool = { true }
    var groups: () -> [WindowGroup] = { [] }

    /// The window heard now in each group, the windows in no group under nil.
    private(set) var heard: [UUID?: UUID] = [:]
    /// The windows that had yielded their sound when it was last worked out.
    private var yielded: Set<UUID> = []
    private var order: [UUID] = Preferences.soundOrder
    private var playOrder: [UUID] = Preferences.playOrder
    private var refreshing = false
    private var again = false
    private var quiet = 0

    /// The window becomes the one heard in its group, ahead of the others.
    func take(_ window: PlayerWindowController) {
        guard quiet == 0 else { return refresh() }
        if order.first != window.id {
            order.removeAll { $0 == window.id }
            order.insert(window.id, at: 0)
            Preferences.soundOrder = Array(order.prefix(100))
        }
        refresh()
    }

    /// The window was played by hand: in a group where only one plays, the others pause.
    func started(_ window: PlayerWindowController) {
        if playOrder.first != window.id {
            playOrder.removeAll { $0 == window.id }
            playOrder.insert(window.id, at: 0)
            Preferences.playOrder = Array(playOrder.prefix(100))
        }
    }

    /// Runs `body` without anything in it taking the sound, such as turning every window's sound on at once.
    func withoutTaking(_ body: () -> Void) {
        quiet += 1
        body()
        quiet -= 1
        refresh()
    }

    /// The group the window is in, nil when none; a group since removed counts as none.
    func groupKey(of window: PlayerWindowController) -> UUID? {
        guard let id = window.config.group, groups().contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// The window heard in the same group as this one.
    func heard(beside window: PlayerWindowController) -> UUID? {
        heard[groupKey(of: window)] ?? nil
    }

    private func oneSound(_ key: UUID?) -> Bool {
        guard let key else { return enabled() }
        return groups().first { $0.id == key }?.oneSound ?? false
    }

    /// Whether the window has its sound on but another window in its group is heard.
    func hasYielded(_ window: PlayerWindowController) -> Bool {
        let key = groupKey(of: window)
        guard oneSound(key), let heard = heard[key] ?? nil, heard != window.id else { return false }
        // A paused window is not giving anything up: playing it takes the sound anyway.
        return window.wantsSound && !window.userPaused && !window.schedulePaused
    }

    /// Works out again which windows play and which are heard, after anything that may change it:
    /// playing, pausing, muting, showing, hiding or closing a window, or changing a group.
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
            let currentGroups = groups()
            let groupByID = Dictionary(uniqueKeysWithValues: currentGroups.map { ($0.id, $0) })
            let keyed = all.map { window -> (window: PlayerWindowController, key: UUID?) in
                let key = window.config.group.flatMap { groupByID[$0]?.id }
                return (window, key)
            }

            // Only one playing: the others pause, which comes back here for the sound.
            let onePlaying = Set(currentGroups.filter(\.onePlaying).map(\.id))
            let stopping = Self.toPause(
                keyed.map { ($0.window.id, $0.key, $0.window.isPlayingForGroup) },
                order: playOrder, onePlaying: { $0.map(onePlaying.contains) ?? false }
            )
            for (id, winner) in stopping {
                guard let window = all.first(where: { $0.id == id }) else { continue }
                let other = all.first { $0.id == winner }?.config.name ?? ""
                log(L("[%@] 同群組的「%@」在播放，暫停這個", window.config.name, other))
                window.togglePause(byUser: false)
            }

            let generalOneSound = enabled()
            let next = Self.heard(
                keyed.map { ($0.window.id, $0.key, $0.window.canBeHeard) },
                // A window heard while shown larger comes first, without changing the saved order.
                order: Self.placingFirst(all.filter(\.heardWhileLarge).map(\.id), in: order),
                oneSound: { key in
                    guard let key else { return generalOneSound }
                    return groupByID[key]?.oneSound ?? false
                }
            )
            // Also whether each window yields: one moved into or out of a group may change that
            // while the window heard in each group stays the same.
            let yieldedNow = Set(keyed.filter { entry in
                guard oneSound(entry.key), let winner = next[entry.key], winner != entry.window.id else { return false }
                let window = entry.window
                return window.wantsSound && !window.userPaused && !window.schedulePaused
            }.map(\.window.id))
            guard next != heard || yieldedNow != yielded else { continue }
            yielded = yieldedNow
            for (key, id) in next where heard[key] != id {
                guard let window = all.first(where: { $0.id == id }) else { continue }
                if let before = all.first(where: { $0.id == heard[key] ?? nil }), before.canBeHeard {
                    log(L("[%@] 讓出聲音給「%@」", before.config.name, window.config.name))
                }
                log(L("[%@] 拿到聲音", window.config.name))
            }
            heard = next
            // Each window applies its own share: the one heard plays aloud, the others quietly.
            all.forEach { $0.soundFocusChanged() }
        } while again && rounds < 4
    }

    /// The window heard in each group where only one is, of windows given in the settings' order.
    static func heard(_ windows: [(id: UUID, group: UUID?, canBeHeard: Bool)], order: [UUID],
                      oneSound: (UUID?) -> Bool) -> [UUID?: UUID] {
        var result: [UUID?: UUID] = [:]
        let keys = windows.reduce(into: [UUID?]()) { keys, window in
            if !keys.contains(window.group) { keys.append(window.group) }
        }
        for key in keys where oneSound(key) {
            let members = windows.filter { $0.group == key }.map { ($0.id, $0.canBeHeard) }
            if let id = choose(members, order: order) { result[key] = id }
        }
        return result
    }

    /// The order with these windows ahead of the rest, for as long as they are to be heard first.
    static func placingFirst(_ ids: [UUID], in order: [UUID]) -> [UUID] {
        guard !ids.isEmpty else { return order }
        let first = order.filter(ids.contains) + ids.filter { !order.contains($0) }
        return first + order.filter { !ids.contains($0) }
    }

    /// The windows to pause, each with the one that plays on in its group: in each group where only
    /// one plays, all but the one played last by hand, or else the first in the settings' order.
    static func toPause(_ windows: [(id: UUID, group: UUID?, playing: Bool)], order: [UUID],
                        onePlaying: (UUID?) -> Bool) -> [(UUID, winner: UUID)] {
        var result: [(UUID, winner: UUID)] = []
        let keys = windows.compactMap(\.group).reduce(into: [UUID]()) { if !$0.contains($1) { $0.append($1) } }
        for key in keys where onePlaying(key) {
            let playing = windows.filter { $0.group == key && $0.playing }.map { ($0.id, true) }
            guard playing.count > 1, let winner = choose(playing, order: order) else { continue }
            result += playing.map(\.0).filter { $0 != winner }.map { ($0, winner: winner) }
        }
        return result
    }

    /// Of windows given in the settings' order with whether each could be chosen: the first that
    /// could, by the order given, the others after in the settings' order.
    static func choose(_ windows: [(id: UUID, canBeHeard: Bool)], order: [UUID]) -> UUID? {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return windows.enumerated()
            .filter { $0.element.canBeHeard }
            .min { (rank[$0.element.id] ?? order.count + $0.offset) < (rank[$1.element.id] ?? order.count + $1.offset) }?
            .element.id
    }
}

extension PlayerWindowController {
    /// Whether the window is muted now: by the person's choice, unless it is heard while shown larger.
    var isMuted: Bool { config.muted && !heardWhileLarge }

    /// Whether the window's sound is on, by the person's choice, and it is a window that has sound.
    var wantsSound: Bool {
        !isMuted && (hasSound || isYouTube)
    }

    /// Whether the window could be the one heard: its sound is on and it is playing, or would be
    /// if it could be seen.
    var canBeHeard: Bool {
        wantsSound && !userPaused && !schedulePaused && isVisible
    }

    /// Whether the window is playing something that can be paused, for a group where only one plays.
    var isPlayingForGroup: Bool {
        isVisible && !userPaused && !schedulePaused && canPause
    }

    /// Whether the window has its sound on but plays silently, as another is heard.
    var hasYieldedSound: Bool {
        SoundFocus.shared.hasYielded(self)
    }

    /// Whether nothing is to be heard from the window: muted, or yielded to another.
    var isSilent: Bool {
        isMuted || hasYieldedSound
    }

    /// The window heard changed: plays aloud or quietly to match, and a window that cannot be seen
    /// pauses when it fell silent or plays when it got the sound.
    func soundFocusChanged() {
        applyVolume()
        soundChangedWhileHidden()
    }
}
