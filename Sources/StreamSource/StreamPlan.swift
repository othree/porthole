import Foundation

/// What a window plays, worked out from everything in its address field: one source,
/// every live stream of a YouTube channel, or a hand-written list of sources.
public enum StreamPlan: Equatable, Sendable {
    case single(StreamSource)
    /// A YouTube channel. `streams` is the channel's "live" tab, which lists what is on air;
    /// `live` is the page of its current stream, shown when the list cannot be fetched.
    case channel(Channel)
    /// Several sources, one per line. The window plays one and can switch between them.
    case list([Entry])
    /// A text or Markdown file holding such a list; read it and pass the text to `entries(inFile:)`.
    case file(URL)

    public struct Channel: Equatable, Sendable {
        /// The channel's "live" tab, which lists what is on air.
        public var streams: URL
        /// The page of its current stream, shown when the list cannot be fetched.
        public var live: URL
        /// The handle or legacy name in the address.
        public var name: String
        /// The channel's own page.
        public var home: URL { streams.deletingLastPathComponent() }
    }

    public struct Entry: Equatable, Sendable {
        /// Set when the entry is a YouTube channel: it stands for every stream the channel has on air.
        public var channel: Channel?

        public init(channel: Channel?, name: String?, text: String, source: StreamSource) {
            self.channel = channel
            self.name = name
            self.text = text
            self.source = source
        }

        /// The name written after the address, if any.
        public var name: String?
        /// The address as written, which identifies the entry.
        public var text: String
        public var source: StreamSource
    }

    /// Lines that are empty or start with "#" are ignored. In a list, anything after the
    /// address on a line is the entry's name.
    public static func parse(_ text: String) -> StreamPlan {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard let first = lines.first else { return .single(.empty) }
        if lines.count == 1 {
            if let file = fileURL(first), StreamSource.imageFile(first) == nil { return .file(file) }
            if let channel = channel(first) { return .channel(channel) }
            let source = StreamSource.parse(first)
            // A name after the address, as in a list, is allowed and ignored: the window has its own.
            if source == .invalid, let entry = entry(inLine: first), entry.source != .invalid {
                return entry.channel.map(StreamPlan.channel) ?? .single(entry.source)
            }
            return .single(source)
        }
        return .list(lines.map { line in
            // A line with no address in it is kept, so the mistake can be reported.
            entry(inLine: line) ?? Entry(channel: nil, name: nil, text: line, source: .invalid)
        })
    }

    /// What one line of the address field was taken to be.
    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A camera, with the number of addresses given for it.
            case camera(qualities: Int)
            case youtube, channel, web, image, file, invalid
            /// A folder: every picture in it, in turn.
            case folder
        }

        /// The line's number in the text, counted from 1, empty lines and comments included.
        public var number: Int
        public var kind: Kind
        public var name: String?
    }

    /// How `parse` reads the text, line by line, for showing to the person typing it.
    public static func lines(in text: String) -> [Line] {
        let numbered = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated()
            .map { (number: $0.offset + 1, text: $0.element.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.text.isEmpty && !$0.text.hasPrefix("#") }
        func kind(_ source: StreamSource) -> Line.Kind {
            switch source {
            case .rtsp: .camera(qualities: source.cameraURLs.count)
            case .youtube: .youtube
            case .web: .web
            case .image: .image
            case .empty, .invalid: .invalid
            }
        }
        if numbered.count == 1, let only = numbered.first {
            let name = entry(inLine: only.text)?.name
            switch parse(only.text) {
            case .single(let source): return [Line(number: only.number, kind: kind(source), name: name)]
            case .channel: return [Line(number: only.number, kind: .channel, name: name)]
            case .file(let url): return [Line(number: only.number, kind: isFolder(url) ? .folder : .file, name: nil)]
            case .list: return []
            }
        }
        return numbered.map { line in
            guard let entry = entry(inLine: line.text) else { return Line(number: line.number, kind: .invalid, name: nil) }
            return Line(number: line.number, kind: entry.channel != nil ? .channel : kind(entry.source), name: entry.name)
        }
    }

    /// Whether a path names a folder rather than a list file.
    public static func isFolder(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    /// The pictures in a folder, not its subfolders, in the order Finder sorts names; hidden files are left out.
    /// Each is named after its file, without the file type.
    public static func pictures(inFolder folder: URL) -> [Entry] {
        // Fetch isDirectory in one directory pass instead of stat'ing every file individually.
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return items
            .filter { url in
                StreamSource.imageExtensions.contains(url.pathExtension.lowercased())
                    && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                let name = url.lastPathComponent
                let entryURL = folder.appendingPathComponent(name)
                return Entry(channel: nil, name: (name as NSString).deletingPathExtension, text: entryURL.path, source: .image(entryURL))
            }
    }

    /// The entries in the text of a list file. Plain text has one address per line, optionally
    /// followed by a name. Markdown may use bullets and `[name](address)` links; headings and
    /// other lines without an address are skipped.
    public static func entries(inFile text: String) -> [Entry] {
        text.split(whereSeparator: \.isNewline).compactMap { entry(inLine: String($0)) }
            .filter { $0.source != .invalid }
    }

    private static let bulletPattern = try! NSRegularExpression(pattern: #"^([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?"#)
    private static let markdownLinkPattern = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(\s*<?([^\s>)]+)>?[^)]*\)"#)

    private static func entry(inLine raw: String) -> Entry? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        // A list bullet or number, and a task box.
        let fullRange = NSRange(line.startIndex..., in: line)
        line = bulletPattern.stringByReplacingMatches(in: line, range: fullRange, withTemplate: "")

        // A Markdown link: [name](address)
        let linkRange = NSRange(line.startIndex..., in: line)
        if let match = markdownLinkPattern.firstMatch(in: line, range: linkRange),
           let titleRange = Range(match.range(at: 1), in: line),
           let targetRange = Range(match.range(at: 2), in: line) {
            let name = line[titleRange].trimmingCharacters(in: .whitespaces)
            let address = String(line[targetRange])
            return entry(name: name, address: address)
        }
        var words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let index = words.firstIndex(where: { $0.contains("://") }) else { return nil }
        var address = words.remove(at: index).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        // More camera addresses right after a camera's are the same camera in other resolutions.
        if address.lowercased().hasPrefix("rtsp") {
            // Markdown may wrap each one in angle brackets.
            let brackets = CharacterSet(charactersIn: "<>")
            while index < words.count, words[index].contains("://"),
                  words[index].trimmingCharacters(in: brackets).lowercased().hasPrefix("rtsp") {
                address += " " + words.remove(at: index).trimmingCharacters(in: brackets)
            }
        }
        // What is left is the name, without the punctuation that joined it to the address.
        let name = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|*_`"))
        return entry(name: name, address: address)
    }

    private static func entry(name: String, address: String) -> Entry {
        Entry(channel: channel(address), name: name.isEmpty ? nil : name, text: address, source: StreamSource.parse(address))
    }

    /// A path to a file on this Mac: absolute, starting with "~", or a file:// address.
    private static func fileURL(_ text: String) -> URL? {
        if text.lowercased().hasPrefix("file://") {
            return URL(string: text).flatMap { $0.isFileURL ? $0 : nil }
        }
        if text.hasPrefix("/") {
            return URL(fileURLWithPath: text)
        }
        if text == "~" || text.hasPrefix("~/") {
            return URL(fileURLWithPath: NSHomeDirectory() + text.dropFirst())
        }
        return nil
    }

    /// Whether every address is one the app can show.
    public var isValid: Bool {
        switch self {
        case .single(let source): source != .invalid
        case .channel, .file: true
        case .list(let entries): entries.allSatisfy { $0.source != .invalid }
        }
    }

    /// The addresses of a YouTube channel: its home page or one of its tabs, but not ".../live",
    /// which means the one stream that is on right now.
    private static func channel(_ text: String) -> Channel? {
        guard let components = URLComponents(string: text),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com")
        else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        let tabs = ["streams", "videos", "featured", "shorts", "playlists", "community", "posts", "about"]

        var base: [String]
        var name: String
        if let first = parts.first, first.hasPrefix("@"), first.count > 1 {
            base = [first]
            name = String(first.dropFirst())
        } else if parts.count >= 2, ["channel", "c", "user"].contains(parts[0]) {
            base = [parts[0], parts[1]]
            name = parts[0] == "channel" ? L("YouTube 頻道") : parts[1]
        } else {
            return nil
        }
        let rest = parts.dropFirst(base.count)
        guard rest.isEmpty || (rest.count == 1 && tabs.contains(rest.first ?? "")) else { return nil }
        let root = "https://www.youtube.com/" + base.joined(separator: "/")
        guard let streams = URL(string: root + "/streams"), let live = URL(string: root + "/live") else { return nil }
        name = name.removingPercentEncoding ?? name
        return Channel(streams: streams, live: live, name: name)
    }
}
