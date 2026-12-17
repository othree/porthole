import Foundation
import Testing
@testable import StreamSource

private let player = "?autoplay=1&mute=1&enablejsapi=1&controls=0&playsinline=1&rel=0"

@Test func emptyAndInvalidText() {
    #expect(StreamSource.parse("  \n") == .empty)
    #expect(StreamSource.parse("192.168.0.1") == .invalid)
    #expect(StreamSource.parse("ftp://example.com/x") == .invalid)
    #expect(StreamSource.parse("not a url") == .invalid)
}

@Test func rewritesProtectStreamToPlainRTSP() {
    let source = StreamSource.parse(" rtsps://192.168.0.1:7441/AbCdEf123456?enableSrtp\n")
    #expect(source == .rtsp(URL(string: "rtsp://192.168.0.1:7447/AbCdEf123456")!))
}

@Test func keepsPlainRTSPUnchanged() {
    let text = "rtsp://user:pass@192.168.0.1:7447/AbCdEf123456?x=1"
    #expect(StreamSource.parse(text) == .rtsp(URL(string: text)!))
}

@Test func keepsCustomPortOfOtherRTSPSServers() {
    #expect(StreamSource.parse("rtsps://camera.local:322/live") == .rtsp(URL(string: "rtsp://camera.local:322/live")!))
}

@Test(arguments: [
    "https://www.youtube.com/watch?v=jfKfPfyJRdk",
    "https://youtube.com/watch?v=jfKfPfyJRdk&t=10s",
    "https://m.youtube.com/watch?feature=share&v=jfKfPfyJRdk",
    "https://youtu.be/jfKfPfyJRdk?si=abc",
    "https://www.youtube.com/live/jfKfPfyJRdk",
    "https://www.youtube.com/embed/jfKfPfyJRdk",
    "https://www.youtube.com/shorts/jfKfPfyJRdk",
])
func recognizesYouTubeVideoLinks(text: String) {
    #expect(StreamSource.parse(text) == .youtube(
        embed: URL(string: "https://www.youtube.com/embed/jfKfPfyJRdk" + player)!,
        page: URL(string: "https://www.youtube.com/watch?v=jfKfPfyJRdk")!
    ))
}

@Test func recognizesChannelLivePageByChannelID() {
    let source = StreamSource.parse("https://www.youtube.com/channel/UCSJ4gkVC6NrvII8umztf0Ow/live")
    let expected = "https://www.youtube.com/embed/live_stream?channel=UCSJ4gkVC6NrvII8umztf0Ow&autoplay=1&mute=1&enablejsapi=1&controls=0&playsinline=1&rel=0"
    #expect(source == .youtube(
        embed: URL(string: expected)!,
        page: URL(string: "https://www.youtube.com/channel/UCSJ4gkVC6NrvII8umztf0Ow/live")!
    ))
}

@Test func channelLivePageByHandleHasNoEmbeddedPlayer() {
    let handle = "https://www.youtube.com/@LofiGirl/live"
    #expect(StreamSource.parse(handle + "?si=abc") == .youtube(embed: nil, page: URL(string: handle)!))
    let legacy = "https://www.youtube.com/c/SomeChannel/live"
    #expect(StreamSource.parse(legacy) == .youtube(embed: nil, page: URL(string: legacy)!))
}

@Test func otherPagesAreShownAsWebPages() {
    #expect(StreamSource.parse("https://www.youtube.com/") == .web(URL(string: "https://www.youtube.com/")!))
    #expect(StreamSource.parse("http://192.168.0.69:8123/lovelace/cam") == .web(URL(string: "http://192.168.0.69:8123/lovelace/cam")!))
    // A look-alike host is not YouTube.
    #expect(StreamSource.parse("https://notyoutube.com/watch?v=jfKfPfyJRdk") == .web(URL(string: "https://notyoutube.com/watch?v=jfKfPfyJRdk")!))
}

@Test func titleLookupCoversVideoPagesOnly() {
    let video = URL(string: "https://www.youtube.com/watch?v=jfKfPfyJRdk")!
    #expect(StreamSource.youtubeTitleLookupURL(forPage: video)?.absoluteString
        == "https://www.youtube.com/oembed?format=json&url=https://www.youtube.com/watch?v%3DjfKfPfyJRdk")
    #expect(StreamSource.youtubeTitleLookupURL(forPage: URL(string: "https://www.youtube.com/@LofiGirl/live")!) == nil)
}

@Test func handleBecomesTheName() {
    #expect(StreamSource.youtubeHandle(inPage: URL(string: "https://www.youtube.com/@LofiGirl/live")!) == "LofiGirl")
    #expect(StreamSource.youtubeHandle(inPage: URL(string: "https://www.youtube.com/watch?v=jfKfPfyJRdk")!) == nil)
    #expect(StreamSource.youtubeHandle(inPage: URL(string: "https://www.youtube.com/c/Some/live")!) == nil)
}

@Test func longTitlesAreShortened() {
    #expect(StreamSource.windowName(fromTitle: "  Short title \n") == "Short title")
    let long = StreamSource.windowName(fromTitle: "Big Buck Bunny 60fps 4K - Official Blender Foundation Short Film")
    #expect(long == "Big Buck Bunny 60fps 4K - Official Blen…")
    #expect(long.count == 40)
}

@Test func oneAddressIsASingleSource() {
    #expect(StreamPlan.parse("") == .single(.empty))
    #expect(StreamPlan.parse(" rtsp://192.168.0.1:7447/abc \n") == .single(.rtsp(URL(string: "rtsp://192.168.0.1:7447/abc")!)))
    // ".../live" is the one stream that is on now, not the whole channel.
    if case .single(.youtube) = StreamPlan.parse("https://www.youtube.com/@LofiGirl/live") {} else {
        Issue.record("expected a single YouTube source")
    }
    #expect(!StreamPlan.parse("nonsense").isValid)
}

@Test func channelAddressesListTheChannelsStreams() {
    let expected = StreamPlan.channel(.init(
        streams: URL(string: "https://www.youtube.com/@LofiGirl/streams")!,
        live: URL(string: "https://www.youtube.com/@LofiGirl/live")!,
        name: "LofiGirl"
    ))
    #expect(StreamPlan.parse("https://www.youtube.com/@LofiGirl") == expected)
    #expect(StreamPlan.parse("https://youtube.com/@LofiGirl/videos?si=x") == expected)
    #expect(StreamPlan.parse("https://www.youtube.com/@LofiGirl/streams") == expected)
    #expect(StreamPlan.parse("https://www.youtube.com/channel/UCSJ4gkVC6NrvII8umztf0Ow") == .channel(.init(
        streams: URL(string: "https://www.youtube.com/channel/UCSJ4gkVC6NrvII8umztf0Ow/streams")!,
        live: URL(string: "https://www.youtube.com/channel/UCSJ4gkVC6NrvII8umztf0Ow/live")!,
        name: "YouTube 頻道"
    )))
    // Not a channel.
    #expect(StreamPlan.parse("https://www.youtube.com/feed/subscriptions") == .single(.web(URL(string: "https://www.youtube.com/feed/subscriptions")!)))
}

@Test func severalLinesAreAList() {
    let plan = StreamPlan.parse("""
    # cameras
    rtsp://192.168.0.1:7447/abc 前門

    https://youtu.be/jfKfPfyJRdk
    """)
    guard case .list(let entries) = plan else {
        Issue.record("expected a list")
        return
    }
    #expect(entries.count == 2)
    #expect(entries[0].name == "前門")
    #expect(entries[0].source == .rtsp(URL(string: "rtsp://192.168.0.1:7447/abc")!))
    #expect(entries[1].name == nil)
    #expect(entries[1].text == "https://youtu.be/jfKfPfyJRdk")
    #expect(plan.isValid)
    #expect(!StreamPlan.parse("rtsp://a/b\nnonsense").isValid)
}

@Test func aPathIsAListFile() {
    #expect(StreamPlan.parse("/Users/me/lofi-streams.md") == .file(URL(fileURLWithPath: "/Users/me/lofi-streams.md")))
    #expect(StreamPlan.parse("~/lists/cams.txt") == .file(URL(fileURLWithPath: NSHomeDirectory() + "/lists/cams.txt")))
    #expect(StreamPlan.parse("file:///tmp/a%20b.txt") == .file(URL(fileURLWithPath: "/tmp/a b.txt")))
}

@Test func markdownListFilesAreUnderstood() {
    let entries = StreamPlan.entries(inFile: """
    # Lofi streams

    Some text without an address.

    - [Lofi Girl](https://www.youtube.com/watch?v=jfKfPfyJRdk)
    * https://youtu.be/4xDzrJKXOOY synthwave radio
    1. 前門 - rtsp://192.168.0.1:7447/abc
    - [ ] <https://www.youtube.com/watch?v=aqz-KE-bpKQ>
    https://example.com/page
    """)
    #expect(entries.map(\.name) == ["Lofi Girl", "synthwave radio", "前門", nil, nil])
    #expect(entries.map(\.text) == [
        "https://www.youtube.com/watch?v=jfKfPfyJRdk", "https://youtu.be/4xDzrJKXOOY",
        "rtsp://192.168.0.1:7447/abc", "https://www.youtube.com/watch?v=aqz-KE-bpKQ", "https://example.com/page",
    ])
    #expect(entries[2].source == .rtsp(URL(string: "rtsp://192.168.0.1:7447/abc")!))
}

@Test func listsMayMixChannelsVideosAndCameras() {
    guard case .list(let entries) = StreamPlan.parse("""
    https://www.youtube.com/@LofiGirl
    https://www.youtube.com/@ChilledCow/streams 另一個頻道
    https://youtu.be/jfKfPfyJRdk
    rtsp://192.168.0.1:7447/abc 前門
    """) else {
        Issue.record("expected a list")
        return
    }
    #expect(entries.map { $0.channel?.name } == ["LofiGirl", "ChilledCow", nil, nil])
    #expect(entries[1].channel?.home == URL(string: "https://www.youtube.com/@ChilledCow/"))
    #expect(entries[1].name == "另一個頻道")
    #expect(entries[3].source == .rtsp(URL(string: "rtsp://192.168.0.1:7447/abc")!))
}

@Test func localAndInternetHostsAreToldApart() {
    for host in ["192.168.0.1", "10.0.1.5", "172.16.3.4", "172.31.255.1", "169.254.1.1", "127.0.0.1",
                 "100.100.1.2", "nvr.local", "nvr", "localhost", "[fd12::1]", "fe80::1"] {
        #expect(StreamSource.isLocalHost(host), "\(host) should be local")
    }
    for host in ["8.8.8.8", "172.32.0.1", "192.169.0.1", "www.youtube.com", "cam.example.com", "2001:db8::1"] {
        #expect(!StreamSource.isLocalHost(host), "\(host) should not be local")
    }
}


@Test func rtspsKeepsQueryParametersOtherThanProtectsSwitch() {
    #expect(StreamSource.parse("rtsps://cam.example.com:322/live?token=abc&enableSrtp")
        == .rtsp(URL(string: "rtsp://cam.example.com:322/live?token=abc")!))
    #expect(StreamSource.parse("rtsps://192.168.0.1:7441/alias?enableSrtp")
        == .rtsp(URL(string: "rtsp://192.168.0.1:7447/alias")!))
}

// MARK: - One camera, several resolutions

@Test func severalCameraAddressesOnOneLineAreOneCamera() {
    let high = URL(string: "rtsp://192.168.0.1:7447/high")!
    let low = URL(string: "rtsp://192.168.0.1:7447/low")!
    let source = StreamSource.parse("rtsps://192.168.0.1:7441/high?enableSrtp  rtsp://192.168.0.1:7447/low")
    #expect(source == .rtsp(high, alternates: [low]))
    #expect(source.cameraURLs == [high, low])
    #expect(StreamPlan.parse("rtsp://192.168.0.1:7447/high rtsp://192.168.0.1:7447/low") == .single(source))
    // The same address twice is one address; a line mixing in something else is a mistake.
    #expect(StreamSource.parse("rtsp://192.168.0.1:7447/high rtsp://192.168.0.1:7447/high") == .rtsp(high))
    #expect(StreamSource.parse("rtsp://192.168.0.1:7447/high https://example.com") == .invalid)
}

@Test func aListEntryMayCarrySeveralCameraAddressesAndAName() {
    let plan = StreamPlan.parse("""
    rtsp://192.168.0.1:7447/high rtsp://192.168.0.1:7447/low 門口
    https://www.youtube.com/watch?v=jfKfPfyJRdk 音樂
    """)
    guard case .list(let entries) = plan else {
        Issue.record("not a list")
        return
    }
    #expect(entries[0].name == "門口")
    #expect(entries[0].source.cameraURLs.count == 2)
    #expect(entries[1].name == "音樂")
}

@Test func picksTheSmallestStreamThatCoversTheWindow() {
    let heights: [Int?] = [1080, 360, 720]
    #expect(CameraQuality.pick(heights: heights, needed: 328) == 1)
    #expect(CameraQuality.pick(heights: heights, needed: 688) == 2)
    // A shade under the window's rows is not enough: smaller streams are squeezed harder.
    #expect(CameraQuality.pick(heights: heights, needed: 387) == 2)
    #expect(CameraQuality.pick(heights: heights, needed: 780) == 0)
    // A step or more above that, as far as there are sizes.
    #expect(CameraQuality.pick(heights: heights, needed: 328, step: 1) == 2)
    #expect(CameraQuality.pick(heights: heights, needed: 328, step: Int.max) == 0)
    #expect(CameraQuality.pick(heights: heights, needed: 688, step: 1) == 0)
    #expect(CameraQuality.pick(heights: heights, needed: 2000, step: 1) == 0)
    #expect(CameraQuality.pick(heights: heights, needed: 1048) == 0)
    // Nothing is big enough: the biggest there is.
    #expect(CameraQuality.pick(heights: heights, needed: 2000) == 0)
    // Unknown ones are left alone; with nothing known there is nothing to pick.
    #expect(CameraQuality.pick(heights: [nil, 360], needed: 1000) == 1)
    #expect(CameraQuality.pick(heights: [nil, nil], needed: 1000) == nil)
}

@Test func describesEachLineOfTheAddressField() {
    let lines = StreamPlan.lines(in: """
    # cameras
    rtsp://192.168.0.1:7447/high rtsp://192.168.0.1:7447/low 門口

    https://www.youtube.com/@LofiGirl
    not an address
    https://example.com 首頁
    """)
    #expect(lines.map(\.number) == [2, 4, 5, 6])
    #expect(lines.map(\.kind) == [.camera(qualities: 2), .channel, .invalid, .web])
    #expect(lines[0].name == "門口")
    // One line on its own may be things a list cannot hold.
    #expect(StreamPlan.lines(in: "~/streams.md").map(\.kind) == [.file])
    #expect(StreamPlan.lines(in: "\nrtsp://192.168.0.1:7447/a").map(\.number) == [2])
    // A name after a single address is taken as a name, as it would be in a list.
    #expect(StreamPlan.lines(in: "rtsp://192.168.0.1:7447/a 門口") == [StreamPlan.Line(number: 1, kind: .camera(qualities: 1), name: "門口")])
    #expect(StreamPlan.lines(in: "just words").map(\.kind) == [.invalid])
    #expect(StreamPlan.lines(in: "  \n").isEmpty)
}

@Test func angleBracketedCameraAddressesStayOneCamera() {
    let entries = StreamPlan.entries(inFile: "- <rtsp://192.168.0.1:7447/high> <rtsp://192.168.0.1:7447/low> 門口")
    #expect(entries.first?.source.cameraURLs.count == 2)
    #expect(entries.first?.name == "門口")
}

// MARK: - Whose pictures are shown

@Test func aCandidateTakesOverWithItsFirstPicture() {
    var feed = FeedOwnership()
    feed.setOwner(1)
    let r1 = feed.admit(1)
    #expect(r1 == .show)
    // A connection nobody asked for is ignored.
    let r2 = feed.admit(2)
    #expect(r2 == .drop)
    feed.setCandidate(2)
    let r3 = feed.admit(2)
    #expect(r3 == .takeOver)
    let r4 = feed.admit(2)
    #expect(r4 == .show)
    // The one it replaced may still deliver a picture or two.
    let r5 = feed.admit(1)
    #expect(r5 == .drop)
}

@Test func aWithdrawnCandidateCannotTakeOver() {
    var feed = FeedOwnership()
    feed.setOwner(1)
    feed.setCandidate(2)
    // The window went back to its small size before the larger stream arrived.
    let r6 = feed.withdraw(2)
    #expect(r6)
    // Its first picture still turns up, from its own thread.
    let r7 = feed.admit(2)
    #expect(r7 == .drop)
    let r8 = feed.admit(1)
    #expect(r8 == .show)
}

@Test func withdrawingTooLateSaysSo() {
    var feed = FeedOwnership()
    feed.setOwner(1)
    feed.setCandidate(2)
    let r9 = feed.admit(2)
    #expect(r9 == .takeOver)
    // It is the connection now; the caller must treat it as such rather than stop it.
    let r10 = feed.withdraw(2)
    #expect(!r10)
    let r11 = feed.admit(2)
    #expect(r11 == .show)
}

@Test func nobodyTakesOverWhileNothingIsShown() {
    var feed = FeedOwnership()
    feed.setCandidate(2)
    let r12 = feed.admit(2)
    #expect(r12 == .drop)
    feed.setOwner(3)
    #expect(feed.candidate == nil)
}

// MARK: - Remembered stream addresses

@Test func readsWhenAStreamAddressExpires() {
    let manifest = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1765812345/ei/abc/id/x.1/file/index.m3u8")!
    #expect(CachedStream.expiry(of: manifest) == Date(timeIntervalSince1970: 1_765_812_345))
    let direct = URL(string: "https://rr1.googlevideo.com/videoplayback?expire=1765812345&ei=abc")!
    #expect(CachedStream.expiry(of: direct) == Date(timeIntervalSince1970: 1_765_812_345))
    #expect(CachedStream.expiry(of: URL(string: "https://example.com/live.m3u8")!) == nil)
    #expect(CachedStream.expiry(of: URL(string: "https://example.com/expire/soon/x")!) == nil)
}

@Test func aRememberedAddressIsUsedOnlyWhileItHasTimeLeft() {
    let now = Date(timeIntervalSince1970: 1_765_800_000)
    let url = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1765812345/x.m3u8")!
    let kept = CachedStream(url: url, liveStatus: "is_live", now: now)
    #expect(kept.isUsable(at: now))
    #expect(!kept.isUsable(at: Date(timeIntervalSince1970: 1_765_812_200)))
    // Without a stated expiry: an hour from the lookup.
    let plain = CachedStream(url: URL(string: "https://example.com/live.m3u8")!, liveStatus: "is_live", now: now)
    #expect(plain.isUsable(at: now.addingTimeInterval(3000)))
    #expect(!plain.isUsable(at: now.addingTimeInterval(3500)))
}

@Test func aSingleLineMayEndInAName() {
    let high = URL(string: "rtsp://192.168.0.1:7447/high")!
    let low = URL(string: "rtsp://192.168.0.1:7447/low")!
    #expect(StreamPlan.parse("rtsp://192.168.0.1:7447/high rtsp://192.168.0.1:7447/low 門口") == .single(.rtsp(high, alternates: [low])))
    #expect(StreamPlan.parse("https://example.com 首頁") == .single(.web(URL(string: "https://example.com")!)))
    #expect(StreamPlan.parse("just words") == .single(.invalid))
    #expect(!StreamPlan.parse("just words").isValid)
}

@Test func picturesFromTheWebAndThisMac() {
    #expect(StreamSource.parse("https://example.com/radar/latest.PNG?t=1") == .image(URL(string: "https://example.com/radar/latest.PNG?t=1")!))
    #expect(StreamSource.parse("https://example.com/radar/") == .web(URL(string: "https://example.com/radar/")!))
    #expect(StreamPlan.parse("/Users/me/Pictures/map.jpg") == .single(.image(URL(fileURLWithPath: "/Users/me/Pictures/map.jpg"))))
    #expect(StreamPlan.parse("~/Pictures/cat.gif") == .single(.image(URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/cat.gif"))))
    #expect(StreamPlan.parse("file:///tmp/a%20b.heic") == .single(.image(URL(fileURLWithPath: "/tmp/a b.heic"))))
    // A list file is still a list file.
    #expect(StreamPlan.parse("/Users/me/list.txt") == .file(URL(fileURLWithPath: "/Users/me/list.txt")))
    // In a list, pictures sit beside other sources.
    let lines = StreamPlan.lines(in: "https://example.com/a.webp 地圖\nfile:///tmp/b.png\nhttps://www.youtube.com/watch?v=dQw4w9WgXcQ")
    #expect(lines.map(\.kind) == [.image, .image, .youtube])
    #expect(lines.first?.name == "地圖")
}

@Test func folderBecomesItsPicturesInFinderOrder() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("porthole-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["photo 10.jpg", "photo 2.PNG", ".hidden.jpg", "notes.txt", "a.heic"] {
        FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data([1]))
    }
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub.jpg"), withIntermediateDirectories: true)

    #expect(StreamPlan.isFolder(folder))
    guard case .file(let parsed) = StreamPlan.parse(folder.path) else { Issue.record("not a file plan"); return }
    #expect(parsed.standardizedFileURL.path == folder.standardizedFileURL.path)
    #expect(StreamPlan.lines(in: folder.path).map(\.kind) == [.folder])
    let pictures = StreamPlan.pictures(inFolder: folder)
    // Numbers sort as Finder does; hidden files, other files and folders are left out.
    #expect(pictures.map(\.name) == ["a", "photo 2", "photo 10"])
    #expect(pictures.first?.source == .image(folder.appendingPathComponent("a.heic")))
}
