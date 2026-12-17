import AppKit
import CryptoKit
import StreamSource

/// A picture shown in a window, filling it or fitting inside it. Animated GIFs play.
final class StillImageView: NSView {
    private let imageView = NSImageView()

    var fill: Bool {
        didSet { needsLayout = true }
    }

    var image: NSImage? {
        didSet {
            // One picture giving way to another fades, unless motion is to be reduced.
            if oldValue != nil, image != nil, oldValue !== image,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.6
                imageView.layer?.add(fade, forKey: "fade")
            }
            imageView.image = image
            needsLayout = true
        }
    }

    init(fill: Bool) {
        self.fill = fill
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = true
        imageView.wantsLayer = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // Clicks go to the window, as with the other views.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard let size = image?.size, size.width > 0, size.height > 0 else {
            imageView.frame = bounds
            return
        }
        let scaleX = bounds.width / size.width
        let scaleY = bounds.height / size.height
        let scale = fill ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let shown = NSSize(width: size.width * scale, height: size.height * scale)
        imageView.frame = NSRect(
            x: (bounds.width - shown.width) / 2, y: (bounds.height - shown.height) / 2,
            width: shown.width, height: shown.height
        )
    }
}

/// How often a picture from the web is fetched again. A picture on this Mac is read again whenever its file changes.
enum ImageRefresh: String, Codable, CaseIterable {
    /// Kept on this Mac once fetched, and fetched only when there is no copy.
    case never
    case minute, fiveMinutes, quarterHour, hour

    var interval: TimeInterval? {
        switch self {
        case .never: nil
        case .minute: 60
        case .fiveMinutes: 5 * 60
        case .quarterHour: 15 * 60
        case .hour: 60 * 60
        }
    }

    var title: String {
        switch self {
        case .never: L("不更新（沒有存檔時才下載）")
        case .minute: L("每分鐘")
        case .fiveMinutes: L("每 5 分鐘")
        case .quarterHour: L("每 15 分鐘")
        case .hour: L("每小時")
        }
    }
}

/// Pictures from the web, kept on this Mac so they show at once and need not be fetched again.
enum ImageCache {
    private static let folder = AppFolder.url.appendingPathComponent("images")
    /// Web addresses found not to be pictures, so they are not asked again while the app runs.
    static var notPictures: Set<URL> = []

    private static func file(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(digest)
    }

    /// The kept copy and when it was fetched.
    static func read(_ url: URL) -> (data: Data, fetched: Date)? {
        let file = file(for: url)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let fetched = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        return (data, fetched ?? .distantPast)
    }

    static func has(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: file(for: url).path)
    }

    static func write(_ data: Data, for url: URL) {
        // Only this account may read them, as with the addresses: a picture may come from a camera.
        PrivateFile.write(data, to: file(for: url))
    }

    /// Copies not fetched for 90 days go, so pictures no longer used do not pile up.
    static func clean() {
        let limit = Date().addingTimeInterval(-90 * 24 * 3600)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < limit { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// Asks a web address what it is, stopping as soon as the answer comes unless it is a picture,
/// whose data is then kept. An endless stream or a large page is not downloaded.
private final class PictureProbe: NSObject, URLSessionDataDelegate {
    enum Answer {
        case picture(Data)
        /// The server answered, with something other than a picture.
        case notPicture
        /// No answer, an error, or more than a picture could sensibly be: ask again another time.
        case failed
    }

    /// Larger than any snapshot; past this the download is given up.
    static let limit = 50_000_000
    private var data = Data()
    private var answer = Answer.failed
    private let done: (Answer) -> Void

    init(done: @escaping (Answer) -> Void) {
        self.done = done
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { return completionHandler(.cancel) }
        let isPicture = (response.mimeType ?? "").lowercased().hasPrefix("image/")
        answer = isPicture ? .picture(Data()) : .notPicture
        completionHandler(isPicture ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        self.data.append(data)
        if self.data.count > Self.limit {
            answer = .failed
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        switch answer {
        case .picture: done(error == nil ? .picture(data) : .failed)
        case .notPicture: done(.notPicture)  // Cancelled on purpose once the type was known.
        case .failed: done(.failed)
        }
    }

    static func probe(_ url: URL, done: @escaping (Answer) -> Void) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let task = URLSession.shared.dataTask(with: request)
        task.delegate = PictureProbe(done: done)
        task.resume()
    }
}

extension PlayerWindowController {
    /// A web address that is not known to be a picture by its name: shown as a picture
    /// when the server says it is one, and as a web page otherwise.
    func showWebAddress(_ url: URL) {
        if ImageCache.has(url) { return showImage(url) }
        if ImageCache.notPictures.contains(url) { return showWebPage(url) }
        let generation = sourceGeneration
        PictureProbe.probe(url) { [weak self] answer in
            DispatchQueue.main.async {
                guard let self, generation == self.sourceGeneration else { return }
                switch answer {
                case .picture(let data) where NSImage(data: data) != nil:
                    ImageCache.write(data, for: url)
                    self.showImage(url, fetched: data)
                case .notPicture:
                    ImageCache.notPictures.insert(url)
                    self.showWebPage(url)
                default:
                    // Unreachable is not "not a picture": it is asked again next time.
                    self.showWebPage(url)
                }
            }
        }
    }

    /// Shows a picture, from this Mac or the web, and keeps it up to date. `fetched` is the picture's
    /// data when it has just been downloaded.
    func showImage(_ url: URL, fetched: Data? = nil) {
        youtubeMode = nil
        videoView.setSoundAvailable(false)
        stream.stop()
        clearPoster()
        webView = nil
        let view = stillImage ?? StillImageView(fill: config.fillMode == .fill)
        stillImage = view
        videoView.setWebView(view)
        log(L("[%@] 顯示圖片 %@", config.name, url.isFileURL ? url.lastPathComponent : url.host ?? ""))
        let force = imageForceFetch
        imageForceFetch = false
        if let fetched, let image = NSImage(data: fetched) {
            view.image = image
            imageLoadedAt = ProcessInfo.processInfo.systemUptime
            videoView.showMessage(nil)
        } else if !url.isFileURL, !force, let kept = ImageCache.read(url), let image = NSImage(data: kept.data) {
            // The kept copy shows at once; it counts as fetched when it was.
            view.image = image
            imageLoadedAt = ProcessInfo.processInfo.systemUptime - max(Date().timeIntervalSince(kept.fetched), 0)
            videoView.showMessage(nil)
        } else {
            if view.image == nil { videoView.showMessage(L("載入圖片…")) }
            loadImage(url)
        }
        imageTimer?.invalidate()
        // A file is looked at often, as that is cheap; a picture on the web as often as the window's setting says.
        imageTimer = Timer.scheduledTimer(withTimeInterval: url.isFileURL ? 5 : 30, repeats: true) { [weak self] _ in
            self?.refreshImageIfDue(url)
        }
        // A kept copy already older than the setting allows is fetched now, not at the first tick.
        if !url.isFileURL { refreshImageIfDue(url) }
        scheduleSlide()
    }

    func stopImage() {
        imageTimer?.invalidate()
        imageTimer = nil
        slideTimer?.invalidate()
        slideTimer = nil
        imageStamp = nil
        imageLoadedAt = nil
        if let stillImage, videoView.subviews.contains(stillImage) { videoView.setWebView(nil) }
        stillImage = nil
    }

    private var shownPicture: URL? {
        switch current.source {
        case .image(let url): url
        case .web(let url): stillImage != nil ? url : nil
        default: nil
        }
    }

    private func refreshImageIfDue(_ url: URL) {
        guard shownPicture == url, panel.isVisible, darkReasons.isEmpty else { return }
        if url.isFileURL {
            if Self.modificationDate(url) != imageStamp { loadImage(url) }
            return
        }
        let since = imageLoadedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? .infinity
        // A picture that failed is tried every minute; otherwise as often as set.
        let interval = webLoadFailed ? 60 : (config.imageUpdate.interval ?? .infinity)
        if since >= interval { loadImage(url) }
    }

    private func loadImage(_ url: URL) {
        let generation = sourceGeneration
        let name = config.name
        imageLoadedAt = ProcessInfo.processInfo.systemUptime
        let done: (Data?, String?) -> Void = { [weak self] data, problem in
            DispatchQueue.main.async {
                guard let self, generation == self.sourceGeneration, let view = self.stillImage else { return }
                if let data, let image = NSImage(data: data) {
                    view.image = image
                    self.webLoadFailed = false
                    self.videoView.showMessage(nil)
                    if !url.isFileURL { ImageCache.write(data, for: url) }
                    return
                }
                self.webLoadFailed = true
                if !url.isFileURL, !NetworkWatch.shared.isOnline {
                    self.videoView.showMessage(view.image == nil ? L("等待網路連線…") : nil)
                    return
                }
                log(L("[%@] 圖片載入失敗：%@", name, problem ?? L("不是圖片")))
                // A picture already shown stays until a new one comes.
                if view.image == nil { self.videoView.showMessage(L("圖片載入失敗\n稍後自動重試")) }
            }
        }
        if url.isFileURL {
            imageStamp = Self.modificationDate(url)
            DispatchQueue.global(qos: .utility).async {
                do { done(try Data(contentsOf: url), nil) } catch { done(nil, L("讀不到檔案")) }
            }
            return
        }
        // Revalidated, so an unchanged picture is not downloaded again when the server allows.
        var request = URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 30)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { return done(nil, error.localizedDescription) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status) else { return done(nil, "HTTP \(status)") }
            done(data, nil)
        }.resume()
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
