import AppKit
import StreamSource

/// A picture shown in a window, filling it or fitting inside it. Animated GIFs play.
final class StillImageView: NSView {
    private let imageView = NSImageView()

    var fill: Bool {
        didSet { needsLayout = true }
    }

    var image: NSImage? {
        didSet {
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
    case never, minute, fiveMinutes, quarterHour, hour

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
        case .never: "不更新"
        case .minute: "每分鐘"
        case .fiveMinutes: "每 5 分鐘"
        case .quarterHour: "每 15 分鐘"
        case .hour: "每小時"
        }
    }
}

extension PlayerWindowController {
    /// Shows a picture, from this Mac or the web, and keeps it up to date.
    func showImage(_ url: URL) {
        youtubeMode = nil
        videoView.setSoundAvailable(false)
        stream.stop()
        clearPoster()
        webView = nil
        let view = stillImage ?? StillImageView(fill: config.fillMode == .fill)
        stillImage = view
        videoView.setWebView(view)
        if view.image == nil { videoView.showMessage("載入圖片…") }
        log("[\(config.name)] 顯示圖片 \(url.isFileURL ? url.lastPathComponent : url.host ?? "")")
        loadImage(url)
        imageTimer?.invalidate()
        // A file is looked at often, as that is cheap; a picture on the web as often as the window's setting says.
        imageTimer = Timer.scheduledTimer(withTimeInterval: url.isFileURL ? 5 : 30, repeats: true) { [weak self] _ in
            self?.refreshImageIfDue(url)
        }
    }

    func stopImage() {
        imageTimer?.invalidate()
        imageTimer = nil
        imageStamp = nil
        imageLoadedAt = nil
        if let stillImage, videoView.subviews.contains(stillImage) { videoView.setWebView(nil) }
        stillImage = nil
    }

    private func refreshImageIfDue(_ url: URL) {
        guard case .image(let shown) = current.source, shown == url,
              panel.isVisible, darkReasons.isEmpty else { return }
        if url.isFileURL {
            if Self.modificationDate(url) != imageStamp { loadImage(url) }
            return
        }
        let since = imageLoadedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? .infinity
        // A picture that failed is tried every minute; otherwise as often as set.
        let interval = webLoadFailed ? 60 : (config.imageRefresh.interval ?? .infinity)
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
                    return
                }
                self.webLoadFailed = true
                if !url.isFileURL, !NetworkWatch.shared.isOnline {
                    self.videoView.showMessage(view.image == nil ? "等待網路連線…" : nil)
                    return
                }
                log("[\(name)] 圖片載入失敗：\(problem ?? "不是圖片")")
                // A picture already shown stays until a new one comes.
                if view.image == nil { self.videoView.showMessage("圖片載入失敗\n稍後自動重試") }
            }
        }
        if url.isFileURL {
            imageStamp = Self.modificationDate(url)
            DispatchQueue.global(qos: .utility).async {
                do { done(try Data(contentsOf: url), nil) } catch { done(nil, "讀不到檔案") }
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
