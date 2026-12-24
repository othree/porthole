import Foundation

/// One stream a window can switch to.
public struct StreamChoice: Identifiable, Equatable, Sendable {
    /// Identifies the choice between launches: a video ID, or the address as written.
    public var key: String
    public var title: String
    public var source: StreamSource
    /// The channel it was found on. Nil for a stream that was listed itself.
    public var channel: ChannelRef?

    public init(key: String, title: String, source: StreamSource, channel: ChannelRef? = nil) {
        self.key = key
        self.title = title
        self.source = source
        self.channel = channel
    }

    /// Tells channels apart by address, since two may go by the same name.
    public struct ChannelRef: Hashable, Sendable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// Choices shown together under one heading.
    public struct Section: Identifiable, Equatable, Sendable {
        /// Nil for the streams that were listed themselves.
        public var channel: ChannelRef?
        public var choices: [StreamChoice]
        public var id: String { channel?.id ?? "" }
    }

    /// The choices by channel, in the order the channels are listed, with the streams that
    /// were listed themselves last.
    public static func sections(of choices: [StreamChoice]) -> [Section] {
        var sections: [Section] = []
        for choice in choices {
            if let index = sections.firstIndex(where: { $0.channel == choice.channel }) {
                sections[index].choices.append(choice)
            } else {
                sections.append(Section(channel: choice.channel, choices: [choice]))
            }
        }
        return sections.filter { $0.channel != nil } + sections.filter { $0.channel == nil }
    }

    public var id: String { key }

    /// The address to open the stream with outside this app: the YouTube page, the web page or the camera URL.
    public var url: URL? {
        switch source {
        case .youtube(_, let page): page
        case .web(let url), .rtsp(let url, _), .image(let url): url
        case .empty, .invalid: nil
        }
    }

    public var isCamera: Bool {
        if case .rtsp = source { return true }
        return false
    }

    /// The cover image, for YouTube videos.
    public var thumbnail: URL? {
        if case .image(let url) = source { return url }
        guard case .youtube(_, let page) = source,
              let video = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value
        else { return nil }
        return URL(string: "https://i.ytimg.com/vi/\(video)/mqdefault.jpg")
    }

    /// A live stream found on a channel.
    public struct Live: Equatable, Sendable {
        public var id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// Turns the entries of a list into choices: a channel becomes its live streams, anything
    /// else stays one choice. The same stream listed twice is offered once.
    ///
    /// - Parameters:
    ///   - canListChannels: whether the tool that lists a channel's streams is there. Without it
    ///     a channel stands for whatever it is broadcasting now.
    ///   - live: the streams last found on a channel.
    ///   - channelName: what a channel calls itself, if known; its handle is used otherwise.
    ///   - title: a title looked up for an entry that was given no name, by the entry's text.
    public static func build(
        from entries: [StreamPlan.Entry], canListChannels: Bool,
        live: (StreamPlan.Channel) -> [Live], channelName: (StreamPlan.Channel) -> String? = { _ in nil },
        title: (String) -> String?
    ) -> [StreamChoice] {
        var result: [StreamChoice] = []
        for entry in entries {
            guard let channel = entry.channel else {
                result.append(StreamChoice(
                    key: entry.text, title: entry.name ?? title(entry.text) ?? shortTitle(entry.text), source: entry.source
                ))
                continue
            }
            guard canListChannels else {
                result.append(StreamChoice(
                    key: channel.live.absoluteString, title: entry.name ?? channel.name,
                    source: .youtube(embed: nil, page: channel.live)
                ))
                continue
            }
            let ref = ChannelRef(id: channel.streams.absoluteString, name: entry.name ?? channelName(channel) ?? channel.name)
            for item in live(channel) {
                let source = StreamSource.parse("https://www.youtube.com/watch?v=\(item.id)")
                guard case .youtube = source else { continue }
                result.append(StreamChoice(key: item.id, title: item.title, source: source, channel: ref))
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.key).inserted }
    }

    /// A stand-in title for an entry: the address without its scheme.
    public static func shortTitle(_ address: String) -> String {
        let text = address.replacingOccurrences(of: #"^[a-z]+://(www\.)?"#, with: "", options: .regularExpression)
        return StreamSource.windowName(fromTitle: text, limit: 48)
    }
}

/// The decisions a window takes about what to play next. Kept apart from the window so each
/// can be tested: they take what the window knows and return what it should do.
public enum StreamRotation {
    /// What follows the end of the current stream, however the end was noticed.
    public enum AfterEnd: Equatable, Sendable {
        /// Several streams to choose from: play the next one, and after the last the first again.
        case next
        /// One video on its own: play it again from the start.
        case replay
        /// One broadcast from a channel or a list: fetch the list again, something else may be on air.
        case lookAgain
        /// One broadcast on its own: there is nothing else to show.
        case nothing
    }

    /// - Parameters:
    ///   - choices: how many streams the window can choose from.
    ///   - isVideo: a recording is playing in the system player, rather than a live broadcast.
    ///   - inPlaylist: the window's address is a channel or a list, even one with nothing in it now.
    public static func afterEnd(choices: Int, isVideo: Bool, inPlaylist: Bool) -> AfterEnd {
        if choices > 1 { return .next }
        if isVideo { return .replay }
        return inPlaylist ? .lookAgain : .nothing
    }

    /// The stream to turn to after the current one ended or would not play. Nil when every
    /// stream was tried in a row without one playing: time to stop and wait.
    ///
    /// - Parameters:
    ///   - keys: the choices, in order, as they are now.
    ///   - current: the stream that just ended.
    ///   - previousIndex: where it was before the list was fetched again. If it is gone from
    ///     the new list, what followed it has moved into its place.
    ///   - skipped: how many streams in a row, this one included, did not play.
    public static func next(keys: [String], current: String?, previousIndex: Int?, skipped: Int) -> String? {
        guard !keys.isEmpty, skipped <= keys.count else { return nil }
        if let current, let index = keys.firstIndex(of: current) {
            return keys[(index + 1) % keys.count]
        }
        return keys[(previousIndex ?? 0) % keys.count]
    }

    /// What a paused window was showing.
    public enum Paused: Equatable, Sendable {
        case camera
        /// A recording in the system player.
        case video
        /// A live broadcast in the system player.
        case broadcast
        /// Anything without a player to carry on with: the embedded player, or a window that
        /// started paused and never loaded its stream.
        case unloaded
    }

    public enum Resume: Equatable, Sendable {
        /// Connect to the camera again; it has no past to resume from.
        case reconnect
        /// Load the source from the beginning, which also notices a broadcast that ended.
        case load
        /// Carry on where the video stopped.
        case carryOn
        /// Jump to what is being broadcast now, with the stream already loaded.
        case jumpToLive
    }

    /// How to play again after a pause of `pausedFor` seconds. A broadcast paused for longer
    /// than `trusted` may be over and its address expired, so it is looked up afresh.
    public static func resume(_ paused: Paused, pausedFor: TimeInterval, trusted: TimeInterval) -> Resume {
        switch paused {
        case .camera: .reconnect
        case .unloaded: .load
        case .video: .carryOn
        case .broadcast: pausedFor <= trusted ? .jumpToLive : .load
        }
    }
}
