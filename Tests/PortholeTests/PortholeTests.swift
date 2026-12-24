import Carbon.HIToolbox
import Foundation
import MQTTKit
import StreamSource
import Testing
@testable import Porthole

// MARK: - Double-click actions

@Test func interpretsWhatADoubleClickShouldOpen() {
    let noFiles: (String) -> Bool = { _ in false }
    #expect(DoubleClickAction.interpret("  ", fileExists: noFiles) == .none)
    #expect(DoubleClickAction.interpret("https://192.168.0.1/protect", fileExists: noFiles)
        == .open(URL(string: "https://192.168.0.1/protect")!))
    #expect(DoubleClickAction.interpret("unifi-protect://open", fileExists: noFiles)
        == .open(URL(string: "unifi-protect://open")!))
    // A path counts as a file only when the file is there.
    #expect(DoubleClickAction.interpret("/tmp/notes.txt", fileExists: { $0 == "/tmp/notes.txt" })
        == .open(URL(fileURLWithPath: "/tmp/notes.txt")))
    #expect(DoubleClickAction.interpret("/tmp/notes.txt", fileExists: noFiles) == .arguments(["/tmp/notes.txt"]))
    // Anything else is handed to the app as arguments.
    #expect(DoubleClickAction.interpret("--new-window https://example.com", fileExists: noFiles)
        == .arguments(["--new-window", "https://example.com"]))
}

@Test func splitsArgumentsKeepingQuotedPhrasesTogether() {
    #expect(DoubleClickAction.splitArguments("a  b   c") == ["a", "b", "c"])
    #expect(DoubleClickAction.splitArguments(#"--profile "My Work" -x"#) == ["--profile", "My Work", "-x"])
    #expect(DoubleClickAction.splitArguments("--name='two words'") == ["--name=two words"])
    #expect(DoubleClickAction.splitArguments(#"a "" b"#) == ["a", "", "b"])
    #expect(DoubleClickAction.splitArguments("") == [])
}

// MARK: - Browser profiles

@Test func readsProfilesFromABrowsersLocalState() {
    let state = #"""
    {"profile": {"info_cache": {
        "Profile 10": {"name": "Ten"},
        "Default": {"name": "Personal"},
        "Profile 2": {"name": "Work"},
        "Profile 3": {}
    }}}
    """#
    let profiles = BrowserProfile.parse(localState: Data(state.utf8))
    // "Default" first, then by number rather than by spelling; a profile without a name shows its folder.
    #expect(profiles.map(\.directory) == ["Default", "Profile 2", "Profile 3", "Profile 10"])
    #expect(profiles.map(\.name) == ["Personal", "Work", "Profile 3", "Ten"])
    #expect(BrowserProfile.parse(localState: Data("{}".utf8)).isEmpty)
    #expect(BrowserProfile.parse(localState: Data("not json".utf8)).isEmpty)
}

// MARK: - yt-dlp

@Test func findsAChecksumInTheReleaseList() {
    let a = String(repeating: "a", count: 64)
    let b = String(repeating: "B", count: 64)
    let sums = """
    \(a)  yt-dlp
    \(b)  yt-dlp_macos
    \(a) *yt-dlp_macos.zip
    tooshort  yt-dlp_linux
    """
    #expect(YTDLP.checksum(for: "yt-dlp_macos", in: sums) == b.lowercased())
    #expect(YTDLP.checksum(for: "yt-dlp", in: sums) == a)
    // The star some tools put before a name is not part of it.
    #expect(YTDLP.checksum(for: "yt-dlp_macos.zip", in: sums) == a)
    #expect(YTDLP.checksum(for: "yt-dlp_linux", in: sums) == nil)
    #expect(YTDLP.checksum(for: "missing", in: sums) == nil)
}

@Test func readsTheReleaseTagFromWhereLatestLeads() {
    #expect(YTDLP.tag(inReleasePage: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12")!) == "2026.12.12")
    #expect(YTDLP.tag(inReleasePage: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest")!) == nil)
    #expect(YTDLP.tag(inReleasePage: URL(string: "https://github.com/login")!) == nil)
    #expect(YTDLP.tag(inReleasePage: URL(string: "https://example.com/yt-dlp/releases/tag/2026.12.12")!) == nil)
    #expect(YTDLP.tag(inReleasePage: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/tag/..")!) == nil)
}

@Test func searchPathCoversRuntimesInTheHomeFolder() {
    let path = YTDLP.searchPath(home: "/Users/me", inherited: "/usr/bin:/custom/bin")
    let folders = path.split(separator: ":").map(String.init)
    #expect(folders.first == "/opt/homebrew/bin")
    #expect(folders.contains("/Users/me/.deno/bin"))
    #expect(folders.contains("/Users/me/.local/bin"))
    // What the app was started with is kept, once.
    #expect(folders.last == "/custom/bin")
    #expect(folders.filter { $0 == "/usr/bin" }.count == 1)
}

// MARK: - Stream statistics

@Test func ratesAreTheSameForEveryReader() {
    let stats = StreamStats()
    let start = Date()
    for _ in 0..<60 {
        stats.count(bytes: 12_500)
    }
    // Before a measurement has run its course there is nothing to report.
    #expect(stats.rates(now: start.addingTimeInterval(1)).fps == 0)
    let first = stats.rates(now: start.addingTimeInterval(2.5))
    let second = stats.rates(now: start.addingTimeInterval(2.6))
    #expect(first.fps > 20 && first.fps < 30)
    #expect(first.fps == second.fps)
    #expect(first.mbps == second.mbps)
    #expect(stats.totalBytes == 750_000)
}

// MARK: - Schedules

private func date(_ weekday: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    // 2026-12-13 is a Sunday (weekday 1).
    var parts = DateComponents(year: 2026, month: 12, day: 12 + weekday, hour: hour, minute: minute)
    parts.timeZone = TimeZone(identifier: "Asia/Taipei")
    return calendar.date(from: parts)!
}

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
    return calendar
}()

@Test func scheduleWithinOneDay() {
    let schedule = ShowSchedule(days: Set(2...6), start: 9 * 60, end: 18 * 60)
    #expect(schedule.isActive(at: date(2, 9), calendar: calendar))
    #expect(schedule.isActive(at: date(6, 17, 59), calendar: calendar))
    #expect(!schedule.isActive(at: date(6, 18), calendar: calendar))
    #expect(!schedule.isActive(at: date(2, 8, 59), calendar: calendar))
    // Saturday is not among the days.
    #expect(!schedule.isActive(at: date(7, 12), calendar: calendar))
}

@Test func schedulePastMidnightBelongsToTheDayItStarts() {
    // Friday and Saturday nights, 22:00 to 07:00.
    let schedule = ShowSchedule(days: [6, 7], start: 22 * 60, end: 7 * 60)
    #expect(schedule.isActive(at: date(6, 23), calendar: calendar))
    // Saturday 03:00 is still Friday night.
    #expect(schedule.isActive(at: date(7, 3), calendar: calendar))
    // Sunday 03:00 is Saturday night.
    #expect(schedule.isActive(at: date(1, 3), calendar: calendar))
    // Friday 03:00 would be Thursday night, which is not chosen.
    #expect(!schedule.isActive(at: date(6, 3), calendar: calendar))
    #expect(!schedule.isActive(at: date(7, 12), calendar: calendar))
    #expect(!schedule.isActive(at: date(7, 7), calendar: calendar))
}

@Test func scheduleWithTheSameStartAndEndIsAllDay() {
    let schedule = ShowSchedule(days: [1, 7], start: 0, end: 0)
    #expect(schedule.isActive(at: date(1, 0), calendar: calendar))
    #expect(schedule.isActive(at: date(7, 23, 59), calendar: calendar))
    #expect(!schedule.isActive(at: date(2, 12), calendar: calendar))
    #expect(schedule.summary == "週末整天")
    #expect(ShowSchedule(days: Set(2...6), start: 22 * 60, end: 7 * 60).summary == "週一到週五 22:00–07:00（隔天）")
    #expect(ShowSchedule(days: [], start: 0, end: 0).summary == "不顯示")
}

@Test func scheduleModes() throws {
    // Kept before there was a choice of mode: those hide, as they did.
    let old = try JSONDecoder().decode(ShowSchedule.self, from: Data(#"{"days":[2],"start":540,"end":1080}"#.utf8))
    #expect(old.mode == .show && old.days == [2] && old.start == 540)
    let saved = try JSONDecoder().decode(ShowSchedule.self, from: JSONEncoder().encode(ShowSchedule(mode: .play)))
    #expect(saved.mode == .play)

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
    func at(_ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: hour))! }
    // Kept in the test to one zone; `pauses` uses the current calendar, so compare through `isActive`.
    let play = ShowSchedule(mode: .play, days: Set(1...7), start: 9 * 60, end: 18 * 60)
    let show = ShowSchedule(mode: .show, days: Set(1...7), start: 9 * 60, end: 18 * 60)
    for hour in [8, 12, 20] {
        let date = at(hour)
        #expect(play.pauses(at: date) == !play.isActive(at: date))
        #expect(!play.hides(at: date))
        #expect(show.hides(at: date) == !show.isActive(at: date))
        #expect(!show.pauses(at: date))
    }
    #expect(ShowSchedule(days: [0, 9], start: 0, end: 0).summary == "不顯示")
}

// MARK: - porthole:// commands

@Test func readsRemoteCommands() throws {
    func read(_ text: String) -> RemoteCommand? { RemoteCommand(url: URL(string: text)!) }
    #expect(read("porthole://show/%E5%A4%A7%E9%96%80") == RemoteCommand(action: .show, target: .window("大門")))
    #expect(read("porthole://hide/all") == RemoteCommand(action: .hide))
    #expect(read("porthole://pause") == RemoteCommand(action: .pause))
    #expect(read("PORTHOLE://Toggle/Front%20Door")?.target == .window("Front Door"))
    // Decoded once: a "%" in a name survives, and an encoded "/" stays in the name.
    #expect(read("porthole://show/50%25%20off")?.target == .window("50% off"))
    #expect(read("porthole://show/100%2541")?.target == .window("100%41"))
    #expect(read("porthole://show/a%2Fb")?.target == .window("a/b"))

    let zoom = try #require(read("porthole://zoom/%E5%A4%A7%E9%96%80?size=8x4&seconds=20"))
    #expect(zoom.action == .zoom && zoom.target == .window("大門"))
    #expect(zoom.size == .huge && zoom.seconds == 20)
    #expect(read("porthole://zoom/a")?.size == nil)
    #expect(read("porthole://zoom/a")?.seconds == 10)
    // A size that is not offered, or a time that is not one, is refused rather than guessed.
    #expect(read("porthole://zoom/a?size=5x5") == nil)
    #expect(read("porthole://zoom/a?seconds=-1") == nil)

    #expect(read("porthole://cameras/hide")?.cameraAction == .hide)
    #expect(read("porthole://cameras") == nil)
    #expect(read("porthole://cameras/zoom") == nil)
    #expect(read("porthole://delete/all") == nil)
    #expect(read("https://show/all") == nil)
}

// MARK: - Shortcuts


@Test func shortcutsNeedAStrongModifierUnlessAFunctionKey() throws {
    #expect(Shortcut(keyCode: kVK_ANSI_H, flags: []) == nil)
    #expect(Shortcut(keyCode: kVK_ANSI_H, flags: [.shift]) == nil)
    // A modifier key by itself is not a shortcut.
    #expect(Shortcut(keyCode: kVK_Command, flags: [.command]) == nil)
    let f5 = try #require(Shortcut(keyCode: kVK_F5, flags: []))
    #expect(f5.text == "F5")
    let shortcut = try #require(Shortcut(keyCode: kVK_ANSI_H, flags: [.command, .shift, .control, .option]))
    // In the order macOS writes them, whatever order they were pressed in.
    #expect(shortcut.text == "⌃⌥⇧⌘H")
    #expect(shortcut.modifierFlags == [.command, .shift, .control, .option])
    #expect(Shortcut(keyCode: kVK_Space, flags: [.option])?.text == "⌥Space")
    #expect(Shortcut(keyCode: kVK_UpArrow, flags: [.control])?.text == "⌃↑")
}

@Test func aShortcutBelongsToOneActionAtATime() {
    let store = SettingsStore()
    let saved = Preferences.hotKeys
    defer { Preferences.hotKeys = saved }
    store.resetShortcuts()
    #expect(store.shortcut(for: .toggleAll)?.text == "⌃⌥⌘H")
    // Giving one action another's keys takes them from the other.
    let cameras = store.shortcut(for: .toggleCameras)
    store.setShortcut(cameras, for: .pauseAll)
    #expect(store.shortcut(for: .pauseAll) == cameras)
    #expect(store.shortcut(for: .toggleCameras) == nil)
    // Setting the default again stores nothing.
    store.setShortcut(HotKeyAction.pauseAll.defaultShortcut, for: .pauseAll)
    #expect(Preferences.hotKeys[.pauseAll] == nil)
    store.resetShortcuts()
    #expect(store.shortcut(for: .toggleCameras)?.text == "⌃⌥⌘C")
}

// MARK: - Protect

@Test func protectAccountAddresses() {
    #expect(ProtectAccount(host: "192.168.1.1", apiKey: "k").baseURL?.absoluteString
        == "https://192.168.1.1/proxy/protect/integration/v1")
    #expect(ProtectAccount(host: " https://nvr.local:8443/ ", apiKey: "k").baseURL?.absoluteString
        == "https://nvr.local:8443/proxy/protect/integration/v1")
    #expect(ProtectAccount(host: "10.0.0.2", apiKey: "k").serverName == "10.0.0.2")
    #expect(!ProtectAccount(host: "10.0.0.2", apiKey: " ").isSet)
    // The key is never sent unencrypted.
    #expect(ProtectAccount(host: "http://10.0.0.2", apiKey: "k").baseURL?.scheme == "https")
    // The certificate learned is not a change the user made.
    var pinned = ProtectAccount(host: "10.0.0.2", apiKey: "k")
    pinned.certificate = "ab"
    #expect(pinned == ProtectAccount(host: "10.0.0.2", apiKey: "k"))
    #expect(pinned != ProtectAccount(host: "10.0.0.2", apiKey: "k2"))
}

@Test func protectStreamTokens() {
    #expect(ProtectStreams.token(in: "rtsps://192.168.1.1:7441/5nPr7RCmueGTKMP7?enableSrtp") == "5nPr7RCmueGTKMP7")
    #expect(ProtectStreams.token(in: "rtsp://192.168.1.1:7447/5nPr7RCmueGTKMP7") == "5nPr7RCmueGTKMP7")
    #expect(ProtectStreams.token(in: "https://youtube.com/watch") == nil)
    let streams = ProtectStreams(high: "rtsps://h:7441/A?enableSrtp", medium: nil, low: "rtsps://h:7441/C?enableSrtp")
    #expect(streams.addresses.count == 2)
    #expect(streams.missing == ["medium"])
    #expect(streams.tokens == ["A", "C"])
}

@Test func protectEvents() {
    func parse(_ text: String) -> ProtectEvent? { ProtectEvent.parse(Data(text.utf8)) }
    let ring = parse(#"{"type":"add","item":{"id":"e1","modelKey":"event","type":"ring","start":1,"device":"cam"}}"#)
    #expect(ring?.kinds == [.ring])
    #expect(ring?.camera == "cam")
    #expect(ring?.end == nil)
    let smart = parse(#"{"type":"update","item":{"id":"e2","type":"smartDetectLine","start":1,"end":2000,"device":"cam","smartDetectTypes":["person","vehicle","licensePlate"]}}"#)
    #expect(smart?.kinds == [.person, .vehicle])
    #expect(smart?.end == Date(timeIntervalSince1970: 2))
    #expect(parse(#"{"type":"add","item":{"id":"e3","type":"smartDetectZone","start":1,"device":"cam","smartDetectTypes":[]}}"#) == nil)
    #expect(parse(#"{"type":"add","item":{"id":"e4","type":"sensorOpened","start":1,"device":"s"}}"#) == nil)
    #expect(parse(#"{"type":"remove","item":{"id":"e1","type":"ring","start":1,"device":"cam"}}"#) == nil)
    #expect(parse("not json") == nil)
}

// MARK: - Mouse actions

@Test func mouseActionsCarryOverFromOlderSettings() throws {
    let id = UUID()
    func decode(_ extra: String) throws -> WindowConfig {
        let json = #"{"id":"\#(id.uuidString)","name":"大門"\#(extra)}"#
        return try JSONDecoder().decode(WindowConfig.self, from: Data(json.utf8))
    }
    // Older settings: a double-click opens, a hold zooms unless its size was "off".
    let zooming = try decode(#","holdZoom":"huge""#)
    #expect(zooming.onClick == .none && zooming.onDoubleClick == .open && zooming.onHold == .zoom)
    #expect(zooming.holdZoom == .huge)
    let still = try decode(#","holdZoom":"off""#)
    #expect(still.onHold == MouseAction.none)
    #expect(still.holdZoom == .large)
    // Newer settings keep what was chosen.
    let chosen = try decode(#","onClick":"pause","onDoubleClick":"none","onHold":"listen""#)
    #expect(chosen.onClick == .pause && chosen.onDoubleClick == MouseAction.none && chosen.onHold == .listen)
    // Only a hold can zoom or listen.
    #expect(!MouseAction.choices(for: .click).contains(.zoom))
    #expect(!MouseAction.choices(for: .doubleClick).contains(.listen))
    #expect(MouseAction.choices(for: .hold).contains(.listen))
}

// MARK: - Dropping links and files

@Test func droppedFilesAndLinksBecomeAddresses() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("porthole-drop-\(UUID().uuidString)/假期 照片")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let plain = folder.deletingLastPathComponent().appendingPathComponent("map.png")
    let spaced = folder.appendingPathComponent("beach day.jpg")
    let other = folder.appendingPathComponent("hill.heic")
    let movie = folder.appendingPathComponent("clip.mp4")
    for file in [plain, spaced, other, movie] { try Data([0]).write(to: file) }
    let youtube = URL(string: "https://www.youtube.com/watch?v=abc123")!

    // One picture: its path, named after it.
    let one = Dropped.newWindow([plain])
    #expect(one.text == (plain.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath)
    #expect(one.name == "map")
    // A space starts a line's name, so such a path is written as a file:// address.
    #expect(Dropped.newWindow([spaced]).text.hasPrefix("file://"))
    // A folder: a slideshow named after it.
    let slideshow = Dropped.newWindow([folder])
    #expect(slideshow.name == "假期 照片")
    #expect(slideshow.refused.isEmpty && !slideshow.text.isEmpty)

    // Several: a list, each picture named after its file, the window after their folder.
    let several = Dropped.newWindow([spaced, other, movie])
    let lines = several.text.split(separator: "\n")
    #expect(lines.count == 2)
    #expect(lines[0].hasPrefix("file://") && lines[0].hasSuffix(" beach day"))
    #expect(several.name == "假期 照片")
    #expect(several.refused == ["clip.mp4"])
    #expect(StreamPlan.parse(several.text).isValid)

    // A link dropped on a field holding one picture's path: both become lines of a list.
    let added = Dropped.appending([youtube], to: one.text + "\n")
    #expect(added.text.split(separator: "\n").count == 2)
    #expect(added.text.hasPrefix("file://"))
    #expect(StreamPlan.parse(added.text).isValid)

    // Nothing usable: nothing to add, and only the name of what was refused.
    let none = Dropped.newWindow([movie])
    #expect(none.text.isEmpty && none.refused == ["clip.mp4"])
}

// MARK: - One window heard at a time

@Test func theWindowHeardIsTheLatestToTakeTheSoundThatIsPlaying() {
    let a = UUID(), b = UUID(), c = UUID()
    // Nobody took the sound yet: the first in the settings that could be heard.
    #expect(SoundFocus.choose([(a, false), (b, true), (c, true)], order: []) == b)
    // C took it last, then B, then A.
    let order = [c, b, a]
    #expect(SoundFocus.choose([(a, true), (b, true), (c, true)], order: order) == c)
    // C paused: B, which took it before, gets it back.
    #expect(SoundFocus.choose([(a, true), (b, true), (c, false)], order: order) == b)
    // B muted or paused too: then A.
    #expect(SoundFocus.choose([(a, true), (b, false), (c, false)], order: order) == a)
    // Nobody playing with sound on: nobody heard.
    #expect(SoundFocus.choose([(a, false), (b, false), (c, false)], order: order) == nil)
    // A window that never took the sound comes after those that did.
    let d = UUID()
    #expect(SoundFocus.choose([(d, true), (a, true)], order: [a]) == a)
}

@Test func groupsKeepTheirOwnSoundAndPlayingRules() {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
    let music = UUID(), cams = UUID()
    // A and B in Music, C and D in Cameras, E in none. All playing with sound on.
    let windows: [(id: UUID, group: UUID?, canBeHeard: Bool)] = [(a, music, true), (b, music, true), (c, cams, true), (d, cams, true), (e, nil, true)]
    // Music hears one, Cameras do not limit sound, and windows in no group follow the general option.
    let heard = SoundFocus.heard(windows, order: [b, d], oneSound: { $0 == music || $0 == nil })
    #expect(heard[music] == b)
    #expect(heard[cams] == nil)
    #expect(heard[nil] == e)
    // Only one playing in Music: A, played after B, plays on; nothing in no group is paused.
    let playing: [(id: UUID, group: UUID?, playing: Bool)] = [(a, music, true), (b, music, true), (c, cams, true), (d, cams, true), (e, nil, true)]
    let stopping = SoundFocus.toPause(playing, order: [a, b], onePlaying: { $0 == music })
    #expect(stopping.map(\.0) == [b])
    #expect(stopping.first?.winner == a)
    // Nobody played by hand yet: the first in the settings plays on.
    #expect(SoundFocus.toPause(playing, order: [], onePlaying: { $0 == music }).map(\.0) == [b])
    // One already paused: nothing to do.
    #expect(SoundFocus.toPause([(a, music, true), (b, music, false)], order: [], onePlaying: { _ in true }).isEmpty)
}

@Test func droppingKeepsFolderNamesAndLeavesAFolderAlone() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("photos.2026-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    // A folder's name keeps everything after a dot.
    #expect(Dropped.newWindow([folder]).name == folder.lastPathComponent)
    // A picture dropped where a folder already is cannot join it.
    let picture = URL(fileURLWithPath: "/tmp/a.png")
    let result = Dropped.appending([picture], to: folder.path)
    #expect(result.text.isEmpty)
    #expect(result.refused == ["a.png"])
}

// MARK: - Protect

@Test func theProtectKeyFollowsARedirectOnlyWithinTheConsole() {
    func may(_ to: String) -> Bool { ProtectClient.mayFollow(from: URL(string: "https://192.168.0.1/a"), to: URL(string: to)) }
    #expect(may("https://192.168.0.1/b"))
    #expect(may("https://192.168.0.1:443/b"))
    #expect(!may("http://192.168.0.1/a"))
    #expect(!may("https://192.168.0.1:8443/a"))
    #expect(!may("https://example.com/a"))
}

// MARK: - Home Assistant

@Test func readsTheBrokersAddressAsPeopleTypeIt() {
    func endpoint(_ text: String) -> String? {
        var account = HomeAssistantAccount()
        account.host = text
        return account.endpoint.map { "\($0.host) \($0.port)" + ($0.tls ? " tls" : "") }
    }
    #expect(endpoint(" 192.168.0.2 ") == "192.168.0.2 1883")
    #expect(endpoint("ha.local:1884") == "ha.local 1884")
    // Home Assistant's own web address: the port there is not the broker's.
    #expect(endpoint("http://ha.local:8123/lovelace") == "ha.local 1883")
    #expect(endpoint("[fe80::1]:1884") == "fe80::1 1884")
    #expect(endpoint("") == nil)
    #expect(endpoint("ha.local:99999") == nil)
    // Encrypted, by the scheme or by the port kept for it.
    #expect(endpoint("mqtts://ha.local") == "ha.local 8883 tls")
    #expect(endpoint("mqtts://ha.local:1884") == "ha.local 1884 tls")
    #expect(endpoint("ha.local:8883") == "ha.local 8883 tls")
    #expect(endpoint("mqtt://ha.local:8883") == "ha.local 8883")
    #expect(endpoint("ws://ha.local:1884") == nil)
}

@Test func readsHomeAssistantCommands() {
    let topics = HomeAssistantTopics(node: "porthole_1")
    let id = UUID()
    func read(_ control: String, _ text: String, node: String = "porthole_1", retain: Bool = false) -> HomeAssistantCommand? {
        topics.command(MQTTMessage(topic: "porthole/\(node)/\(id.uuidString.lowercased())/set/\(control)", text: text, retain: retain))
    }
    #expect(read("show", "OFF") == HomeAssistantCommand(window: id, control: .show, value: .on(false)))
    #expect(read("volume", "30") == HomeAssistantCommand(window: id, control: .volume, value: .volume(0.3)))
    #expect(read("zoom", "ON") == HomeAssistantCommand(window: id, control: .zoom, value: .on(true)))
    #expect(read("reconnect", "PRESS") == HomeAssistantCommand(window: id, control: .reconnect, value: .press))
    #expect(read("volume", "101") == nil)
    #expect(read("volume", "nan") == nil)
    #expect(read("show", "maybe") == nil)
    #expect(read("url", "ON") == nil)
    #expect(read("show", "OFF", node: "porthole_2") == nil)
    // A kept command would be carried out again on every connection.
    #expect(read("show", "OFF", retain: true) == nil)
}

@Test func announcesEachWindowsEntities() throws {
    let topics = HomeAssistantTopics(node: "porthole_1")
    let window = HomeAssistantWindow(id: UUID(), name: "大門")
    let entities = topics.discovery(window, version: "1")
    #expect(entities.count == HomeAssistantControl.allCases.count)
    let ids = try entities.values.map { text -> String in
        let config = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        // What Home Assistant sends to is what the app reads.
        let topic = try #require(config["command_topic"] as? String)
        let payload = topic.hasSuffix("volume") ? "50" : "ON"
        #expect(topics.command(MQTTMessage(topic: topic, text: payload))?.window == window.id)
        return try #require(config["unique_id"] as? String)
    }
    #expect(Set(ids).count == ids.count)
}

@Test func aWindowShownLargerIsHeardFirst() {
    let (a, b, c) = (UUID(), UUID(), UUID())
    #expect(SoundFocus.placingFirst([], in: [a, b]) == [a, b])
    #expect(SoundFocus.placingFirst([b], in: [a, b, c]) == [b, a, c])
    // One that never had the sound still comes first.
    #expect(SoundFocus.placingFirst([c], in: [a, b]) == [c, a, b])
}

@Test func ytdlpVersionsAreComparedByNumber() {
    #expect(YTDLP.isCurrent("2026.12.12", latest: "2026.12.12"))
    #expect(!YTDLP.isCurrent("2026.9.30", latest: "2026.12.12"))
    #expect(!YTDLP.isCurrent("2026.12.12", latest: "2026.12.12.1"))
    // A nightly build newer than the release is left alone.
    #expect(YTDLP.isCurrent("2026.12.20.232815", latest: "2026.12.12"))
}
