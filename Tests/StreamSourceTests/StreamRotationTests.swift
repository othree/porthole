import Foundation
import Testing
@testable import StreamSource

@Suite struct StreamRotationTests {
    // MARK: What follows the end of a stream

    @Test func severalStreamsMoveOn() {
        #expect(StreamRotation.afterEnd(choices: 3, isVideo: false, inPlaylist: true) == .next)
        #expect(StreamRotation.afterEnd(choices: 2, isVideo: true, inPlaylist: true) == .next)
    }

    @Test func oneVideoRepeats() {
        #expect(StreamRotation.afterEnd(choices: 0, isVideo: true, inPlaylist: false) == .replay)
        #expect(StreamRotation.afterEnd(choices: 1, isVideo: true, inPlaylist: true) == .replay)
    }

    @Test func oneBroadcastFromAChannelLooksAtTheListAgain() {
        #expect(StreamRotation.afterEnd(choices: 1, isVideo: false, inPlaylist: true) == .lookAgain)
        #expect(StreamRotation.afterEnd(choices: 0, isVideo: false, inPlaylist: true) == .lookAgain)
    }

    @Test func oneBroadcastOnItsOwnJustEnds() {
        #expect(StreamRotation.afterEnd(choices: 0, isVideo: false, inPlaylist: false) == .nothing)
    }

    // MARK: Which stream is next

    @Test func nextFollowsTheCurrentAndWrapsAround() {
        let keys = ["a", "b", "c"]
        #expect(StreamRotation.next(keys: keys, current: "a", previousIndex: 0, skipped: 1) == "b")
        #expect(StreamRotation.next(keys: keys, current: "c", previousIndex: 2, skipped: 1) == "a")
    }

    @Test func aStreamGoneFromTheListIsFollowedByWhatTookItsPlace() {
        // "b" ended and the refreshed list no longer has it: "c" now sits where it was.
        #expect(StreamRotation.next(keys: ["a", "c", "d"], current: "b", previousIndex: 1, skipped: 1) == "c")
        // The last one ended and is gone: back to the first.
        #expect(StreamRotation.next(keys: ["a", "b"], current: "c", previousIndex: 2, skipped: 1) == "a")
        #expect(StreamRotation.next(keys: ["a", "b"], current: nil, previousIndex: nil, skipped: 1) == "a")
    }

    @Test func givesUpOnceEveryStreamWasTried() {
        let keys = ["a", "b"]
        #expect(StreamRotation.next(keys: keys, current: "a", previousIndex: 0, skipped: 2) == "b")
        #expect(StreamRotation.next(keys: keys, current: "b", previousIndex: 1, skipped: 3) == nil)
        #expect(StreamRotation.next(keys: [], current: "a", previousIndex: 0, skipped: 1) == nil)
    }

    @Test func aSingleStreamIsTriedAgainOnce() {
        #expect(StreamRotation.next(keys: ["a"], current: "a", previousIndex: 0, skipped: 1) == "a")
        #expect(StreamRotation.next(keys: ["a"], current: "a", previousIndex: 0, skipped: 2) == nil)
    }

    // MARK: Playing again after a pause

    @Test func resumingDependsOnWhatWasPaused() {
        #expect(StreamRotation.resume(.camera, pausedFor: 5000, trusted: 60) == .reconnect)
        #expect(StreamRotation.resume(.video, pausedFor: 5000, trusted: 60) == .carryOn)
        #expect(StreamRotation.resume(.unloaded, pausedFor: 1, trusted: 60) == .load)
    }

    @Test func aBroadcastPausedTooLongIsLookedUpAgain() {
        #expect(StreamRotation.resume(.broadcast, pausedFor: 10, trusted: 60) == .jumpToLive)
        #expect(StreamRotation.resume(.broadcast, pausedFor: 60, trusted: 60) == .jumpToLive)
        #expect(StreamRotation.resume(.broadcast, pausedFor: 61, trusted: 60) == .load)
        // A window that started paused has no pause time at all, which counts as very long.
        #expect(StreamRotation.resume(.broadcast, pausedFor: .infinity, trusted: 60) == .load)
    }

    // MARK: Choices

    private var lofi: StreamPlan.Channel { entries()[0].channel! }

    @Test func theSameStreamListedTwiceIsOfferedOnce() {
        let twice = entries() + entries()
        let choices = StreamChoice.build(from: twice, canListChannels: false, live: { _ in [] }, title: { _ in nil })
        #expect(choices.count == 4)
    }

    private func entries() -> [StreamPlan.Entry] {
        guard case .list(let list) = StreamPlan.parse("""
        https://www.youtube.com/@LofiGirl
        https://www.youtube.com/watch?v=aqz-KE-bpKQ Bunny
        rtsp://192.168.0.9:7447/abc
        https://www.youtube.com/watch?v=jfKfPfyJRdk
        """) else { return [] }
        return list
    }

    @Test func aChannelBecomesItsLiveStreams() {
        let choices = StreamChoice.build(
            from: entries(), canListChannels: true,
            live: { _ in [.init(id: "jfKfPfyJRdk", title: "lofi hip hop"), .init(id: "4xDzrJKXOOY", title: "synthwave")] },
            title: { _ in nil }
        )
        #expect(choices.map(\.key) == [
            "jfKfPfyJRdk", "4xDzrJKXOOY", "https://www.youtube.com/watch?v=aqz-KE-bpKQ", "rtsp://192.168.0.9:7447/abc",
            "https://www.youtube.com/watch?v=jfKfPfyJRdk",
        ])
        #expect(choices.prefix(4).map(\.title) == ["lofi hip hop", "synthwave", "Bunny", "192.168.0.9:7447/abc"])
        #expect(choices[3].isCamera)
        #expect(choices[0].thumbnail?.absoluteString == "https://i.ytimg.com/vi/jfKfPfyJRdk/mqdefault.jpg")
        #expect(choices[3].thumbnail == nil)
    }

    @Test func choicesAreGroupedByChannelWithTheRestLast() {
        guard case .list(let list) = StreamPlan.parse("""
        https://www.youtube.com/watch?v=aqz-KE-bpKQ Bunny
        https://www.youtube.com/channel/UCSJ4gkVC6NrvII8umztf0Ow
        https://www.youtube.com/@NASA
        https://www.youtube.com/channel/UCLA_DiR1FfKNvjuUpBHmylQ Space
        rtsp://192.168.0.9:7447/abc
        """) else { return #expect(Bool(false)) }
        var next = 0
        let choices = StreamChoice.build(
            from: list, canListChannels: true,
            live: { _ in next += 1; return [.init(id: "jfKfPfyJRd\(next)", title: "a"), .init(id: "4xDzrJKXOO\(next)", title: "b")] },
            channelName: { $0.name == "NASA" ? nil : "Known" }, title: { _ in nil }
        )
        // What plays next still follows the list.
        #expect(choices.first?.title == "Bunny")
        let sections = StreamChoice.sections(of: choices)
        #expect(sections.map(\.channel?.name) == ["Known", "NASA", "Space", nil])
        #expect(sections.map(\.choices.count) == [2, 2, 2, 2])
        #expect(Set(sections.map(\.id)).count == 4)
    }

    @Test func withoutTheListingToolAChannelStandsForItsCurrentStream() {
        let choices = StreamChoice.build(from: entries(), canListChannels: false, live: { _ in [] }, title: { _ in nil })
        #expect(choices.count == 4)
        #expect(choices[0].key == "https://www.youtube.com/@LofiGirl/live")
        #expect(choices[0].title == lofi.name)
        #expect(choices[0].url == lofi.live)
    }

    @Test func aLookedUpTitleIsUsedWhenNoNameWasWritten() {
        let choices = StreamChoice.build(
            from: entries(), canListChannels: true, live: { _ in [] },
            title: { $0.contains("jfKfPfyJRdk") ? "Lofi Girl" : "ignored for named entries" }
        )
        #expect(choices.map(\.title) == ["Bunny", "ignored for named entries", "Lofi Girl"])
    }
}
