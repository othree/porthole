import Foundation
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
