import Foundation

/// What the text in a window's address field turns out to be.
public enum StreamSource: Equatable, Sendable {
    case empty
    /// A camera stream, played by the built-in RTSP client. `alternates` are other addresses
    /// of the same camera, in other resolutions; the app plays whichever suits the window.
    case rtsp(URL, alternates: [URL] = [])
    /// A YouTube video or live stream. `page` is the address to look the stream up with;
    /// `embed` is YouTube's embedded player for the same video, used when that fails.
    /// A channel's live page addressed by @handle has no embedded player: `embed` is nil,
    /// and the fallback is to show `page` itself.
    case youtube(embed: URL?, page: URL)
    /// Any other web page, shown as is.
    case web(URL)
    /// A still or animated picture: a file on this Mac, or an address ending in a picture's file type.
    case image(URL)
    case invalid

    /// File types taken to be pictures.
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "avif", "tif", "tiff", "bmp"]

    /// Whether the address names a picture by its file type.
    public static func isImage(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// A picture on this Mac, written as a path (absolute or starting with "~") or a file:// address.
    public static func imageFile(_ text: String) -> URL? {
        let url: URL
        if text.lowercased().hasPrefix("file://") {
            guard let file = URL(string: text), file.isFileURL else { return nil }
            url = file
        } else if text.hasPrefix("/") {
            url = URL(fileURLWithPath: text)
        } else if text.hasPrefix("~/") {
            url = URL(fileURLWithPath: NSHomeDirectory() + text.dropFirst())
        } else {
            return nil
        }
        return isImage(url) ? url : nil
    }

    /// Every address of a camera, the one written first leading.
    public var cameraURLs: [URL] {
        if case .rtsp(let url, let alternates) = self { return [url] + alternates }
        return []
    }

    public static func parse(_ text: String) -> StreamSource {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        if let file = imageFile(trimmed) { return .image(file) }
        // Several camera addresses on one line are the same camera in several resolutions.
        let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count > 1 {
            var urls: [URL] = []
            for word in words {
                guard case .rtsp(let url, _) = parse(word) else { return .invalid }
                if !urls.contains(url) { urls.append(url) }
            }
            return .rtsp(urls[0], alternates: Array(urls.dropFirst()))
        }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty
        else { return .invalid }

        switch scheme {
        case "rtsp":
            return components.url.map { .rtsp($0) } ?? .invalid
        case "rtsps":
            // UniFi Protect hands out rtsps://host:7441/alias?enableSrtp; the same stream is
            // served unencrypted as rtsp://host:7447/alias, which the built-in client can play.
            components.scheme = "rtsp"
            if components.port == nil || components.port == 7441 {
                components.port = 7447
            }
            // Only Protect's own switch is dropped. Other cameras put access tokens in the query.
            let kept = (components.queryItems ?? []).filter { $0.name.lowercased() != "enablesrtp" }
            components.queryItems = kept.isEmpty ? nil : kept
            return components.url.map { .rtsp($0) } ?? .invalid
        case "http", "https":
            guard let url = components.url else { return .invalid }
            if let (embed, page) = youtubeURLs(host: host, components: components) {
                return .youtube(embed: embed, page: page)
            }
            return isImage(url) ? .image(url) : .web(url)
        default:
            return .invalid
        }
    }

    /// The embedded-player URL and the canonical page URL for a YouTube link, or nil when the
    /// link is not a video, a live stream, or a channel's live page addressed by channel ID.
    static func youtubeURLs(host: String, components: URLComponents) -> (embed: URL?, page: URL)? {
        let parts = components.path.split(separator: "/").map(String.init)
        var target: String?

        if host == "youtu.be" {
            target = parts.first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "www.youtube-nocookie.com" {
            if parts.first == "watch" {
                target = components.queryItems?.first { $0.name == "v" }?.value
            } else if parts.count >= 2, ["live", "embed", "shorts", "v"].contains(parts[0]), parts[1] != "live_stream" {
                target = parts[1]
            } else if parts.count == 3, parts[0] == "channel", parts[2] == "live", isID(parts[1]) {
                // A channel's current live stream. Only works with the UC… channel ID, not an @handle.
                guard let embed = embedURL(path: "live_stream", extra: [URLQueryItem(name: "channel", value: parts[1])]),
                      let page = URL(string: "https://www.youtube.com/channel/\(parts[1])/live")
                else { return nil }
                return (embed, page)
            } else if parts.last == "live",
                      (parts.count == 2 && parts[0].hasPrefix("@")) || (parts.count == 3 && ["c", "user"].contains(parts[0])) {
                // A channel's live page by handle or legacy name: can be looked up, but not embedded.
                guard let page = URL(string: "https://www.youtube.com/" + parts.joined(separator: "/")) else { return nil }
                return (nil, page)
            }
        }
        guard let target, isID(target), let embed = embedURL(path: target, extra: []),
              let page = URL(string: "https://www.youtube.com/watch?v=\(target)")
        else { return nil }
        return (embed, page)
    }

    /// The address of YouTube's official title lookup for a video page, or nil for pages it
    /// does not cover (a channel's live page).
    public static func youtubeTitleLookupURL(forPage page: URL) -> URL? {
        guard page.path == "/watch" else { return nil }
        var components = URLComponents(string: "https://www.youtube.com/oembed")
        components?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "url", value: page.absoluteString),
        ]
        return components?.url
    }

    /// The handle in a channel live page address, without the "@": a ready-made name for the window.
    public static func youtubeHandle(inPage page: URL) -> String? {
        let parts = page.path.split(separator: "/")
        guard parts.count == 2, parts[1] == "live", parts[0].hasPrefix("@"), parts[0].count > 1 else { return nil }
        return String(parts[0].dropFirst())
    }

    /// Whether a host is on the local network: a private or link-local address, a ".local"
    /// name, or a bare name without a domain. Anything else is taken to be on the internet.
    public static func isLocalHost(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") { return true }
        if host.contains(":") {
            // IPv6: loopback, unique local (fc00::/7) and link-local (fe80::/10).
            return host == "::1" || host.hasPrefix("fc") || host.hasPrefix("fd")
                || ["fe8", "fe9", "fea", "feb"].contains { host.hasPrefix($0) }
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 4, numbers.count == 4 else {
            // A name: local when it has no domain.
            return !host.isEmpty && !host.contains(".")
        }
        switch (numbers[0], numbers[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true // carrier-grade NAT and VPNs such as Tailscale
        default: return false
        }
    }

    /// Shortens a video title to something that fits a menu.
    public static func windowName(fromTitle title: String, limit: Int = 40) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return trimmed.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func embedURL(path: String, extra: [URLQueryItem]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/embed/\(path)"
        // Browsers only allow autoplay without a click when the video starts muted.
        // "enablejsapi" lets the app set the volume afterwards.
        components.queryItems = extra + [
            URLQueryItem(name: "autoplay", value: "1"),
            URLQueryItem(name: "mute", value: "1"),
            URLQueryItem(name: "enablejsapi", value: "1"),
            URLQueryItem(name: "controls", value: "0"),
            URLQueryItem(name: "playsinline", value: "1"),
            URLQueryItem(name: "rel", value: "0"),
        ]
        return components.url
    }
}

/// Choosing among the addresses of one camera.
public enum CameraQuality {
    /// The address to play in a window that shows `needed` pixel rows of picture: the least
    /// detailed one that covers them all, or the most detailed there is.
    ///
    /// A camera's smaller streams are also squeezed harder, so one that is only a little short
    /// of the window looks noticeably soft: none is let off.
    ///
    /// - Parameters:
    ///   - heights: the picture height of each address, nil where it is not known yet.
    ///   - step: how many sizes above that to go, as far as there are any.
    /// - Returns: an index into `heights`; nil when nothing is known, and the caller keeps what it has.
    public static func pick(heights: [Int?], needed: Int, step: Int = 0) -> Int? {
        let known = heights.enumerated().compactMap { index, height in height.map { (index, $0) } }
            .sorted { $0.1 < $1.1 }
        guard !known.isEmpty else { return nil }
        let first = known.firstIndex { $0.1 >= needed } ?? known.count - 1
        let (sum, overflow) = first.addingReportingOverflow(max(step, 0))
        return known[overflow ? known.count - 1 : min(sum, known.count - 1)].0
    }
}

/// Whose pictures a camera window shows, when a second connection is on its way to replace
/// the first. Every connection has a number; zero is nobody.
public struct FeedOwnership: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        case show
        /// Show it, and this connection has just taken over.
        case takeOver
        case drop
    }

    public private(set) var owner = 0
    /// The one connection allowed to take over, with its first picture.
    public private(set) var candidate: Int?

    public init() {}

    /// Shows this connection from now on, and forgets any candidate.
    public mutating func setOwner(_ id: Int) {
        owner = id
        candidate = nil
    }

    public mutating func setCandidate(_ id: Int) {
        candidate = id
    }

    /// Takes back a candidate's permission. False when it is too late: the candidate has
    /// taken over already, and is the connection now.
    public mutating func withdraw(_ id: Int) -> Bool {
        if owner == id { return false }
        if candidate == id { candidate = nil }
        return true
    }

    /// What to do with a picture from this connection.
    public mutating func admit(_ id: Int) -> Decision {
        if id == owner { return .show }
        guard id == candidate, owner != 0 else { return .drop }
        owner = id
        candidate = nil
        return .takeOver
    }
}

/// A stream address looked up for a YouTube page, kept so the next launch need not ask again.
public struct CachedStream: Codable, Equatable, Sendable {
    public var url: URL
    public var liveStatus: String
    /// When the address stops working.
    public var expires: Date

    /// - Parameter now: the time of the lookup. An address that does not say when it
    ///   expires is trusted for an hour.
    public init(url: URL, liveStatus: String, now: Date) {
        self.url = url
        self.liveStatus = liveStatus
        expires = Self.expiry(of: url) ?? now.addingTimeInterval(3600)
    }

    /// Worth trying: it has at least a few minutes left. Whether it really plays is found
    /// out by playing it.
    public func isUsable(at now: Date) -> Bool {
        expires > now.addingTimeInterval(300)
    }

    /// YouTube writes the expiry into its stream addresses, as ".../expire/1765812345/..."
    /// or "...?expire=1765812345".
    public static func expiry(of url: URL) -> Date? {
        let parts = url.pathComponents
        var text: String?
        if let index = parts.firstIndex(of: "expire"), index + 1 < parts.count {
            text = parts[index + 1]
        } else {
            text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "expire" }?.value
        }
        guard let text, let seconds = TimeInterval(text), seconds > 1_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
