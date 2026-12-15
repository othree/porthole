import Foundation

enum YTDLPError: Error, LocalizedError {
    case notInstalled
    case failed(String)
    case timedOut
    case noStream

    var errorDescription: String? {
        switch self {
        case .notInstalled: "沒有安裝 yt-dlp"
        case .failed(let message): "yt-dlp 失敗：\(message)"
        case .timedOut: "yt-dlp 太久沒有回應"
        case .noStream: "yt-dlp 沒有回傳可播放的網址"
        }
    }
}

/// Finds, runs, installs and updates yt-dlp, the tool that turns a YouTube page into a
/// stream URL the system player can open. YouTube has no official way to get that URL,
/// so yt-dlp breaks whenever YouTube changes something and has to be kept current.
final class YTDLP {
    static let shared = YTDLP()
    /// Lookups for several windows run side by side; each takes many seconds.
    private let queue = DispatchQueue(label: "porthole.ytdlp", qos: .userInitiated, attributes: .concurrent)
    /// Only one update or install at a time.
    private let updateLock = NSLock()
    private var installStarted = false
    /// Posted on the main thread after yt-dlp was installed or updated, so YouTube windows can try it.
    static let didChange = Notification.Name("PortholeYTDLPDidChange")
    private let defaults = UserDefaults.standard
    private static let updateInterval: TimeInterval = 24 * 3600
    /// After a failed lookup, an update is only tried again after this long.
    private static let retryUpdateInterval: TimeInterval = 3600
    private static let downloadURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!

    /// Where the copy installed by this app lives. A test build outside the app bundle gets its own folder.
    let managedURL: URL = {
        let folder = Bundle.main.bundleIdentifier == nil ? "Porthole-dev" : "Porthole"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder).appendingPathComponent("bin/yt-dlp")
    }()

    /// The yt-dlp to use: this app's own copy first, then one installed on the system.
    func locate() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [managedURL.path, "/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "\(home)/.local/bin/yt-dlp"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    var isManaged: Bool { locate() == managedURL }

    // MARK: - Stream lookup

    /// Looks up the stream URL of a YouTube page. `completion` runs on the main thread.
    /// When the lookup fails and yt-dlp has not been updated lately, it is updated and tried once more.
    func streamURL(for page: URL, completion: @escaping (Result<Stream, YTDLPError>) -> Void) {
        queue.async { [self] in
            var result = lookUp(page)
            if case .failure(let error) = result {
                // Several windows may fail at once; only the first one updates, the others wait and retry.
                updateLock.lock()
                var updated = false
                if shouldUpdate(after: Self.retryUpdateInterval) {
                    log("yt-dlp：\(error.localizedDescription)，先更新再試一次")
                    updated = updateNow()
                }
                updateLock.unlock()
                if updated {
                    result = lookUp(page)
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// A playable stream, and whether it is live.
    struct Stream {
        var url: URL
        /// yt-dlp's "live_status": is_live, was_live, post_live, is_upcoming or not_live.
        var liveStatus: String
        /// A broadcast that is over (only its recording is left) or has not started.
        var isOffAir: Bool { ["was_live", "post_live", "is_upcoming"].contains(liveStatus) }
    }

    /// One live stream of a channel.
    struct LiveStream {
        var id: String
        var title: String
    }

    /// Lists what a channel is broadcasting right now, from its "live" tab. `completion` runs on the main thread.
    func liveStreams(for streamsPage: URL, completion: @escaping (Result<[LiveStream], YTDLPError>) -> Void) {
        queue.async { [self] in
            let result = listLive(streamsPage)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func listLive(_ streamsPage: URL) -> Result<[LiveStream], YTDLPError> {
        guard let tool = locate() else { return .failure(.notInstalled) }
        // The tab is newest first with the live ones on top, so the first page is enough.
        let output = run(tool, [
            "--flat-playlist", "--playlist-end", "60", "--no-warnings",
            "--print", "%(id)s\t%(live_status)s\t%(title)s", streamsPage.absoluteString,
        ], timeout: 60)
        guard let output else { return .failure(.timedOut) }
        guard output.status == 0 else {
            let reason = output.stderr.split(separator: "\n").last.map(String.init) ?? "結束代碼 \(output.status)"
            return .failure(.failed(reason))
        }
        return .success(output.stdout.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, fields[1] == "is_live" else { return nil }
            return LiveStream(id: String(fields[0]), title: String(fields[2]))
        })
    }

    private func lookUp(_ page: URL) -> Result<Stream, YTDLPError> {
        guard let tool = locate() else { return .failure(.notInstalled) }
        // Prefer HLS (what live streams use, and what the system player handles best), at most 720p:
        // the window is small, and a lower resolution saves bandwidth and decoding.
        // Ordinary videos often have no stream with picture and sound together; the window is
        // muted anyway, so a picture-only H.264 stream ("bv", avc1) is as good.
        let format = [
            "b[protocol^=m3u8][height<=720]",
            "bv[protocol^=m3u8][vcodec^=avc1][height<=720]",
            "b[ext=mp4][height<=720]",
            "bv[ext=mp4][vcodec^=avc1][height<=720]",
            "b",
        ].joined(separator: "/")
        // "manifest_url" is the playlist of every quality together with the sound, which lets the
        // player adapt and gives the window audio. "url" is the single chosen stream, as a fallback.
        let output = run(tool, [
            "--print", "%(live_status)s", "--print", "%(manifest_url)s", "--print", "%(url)s",
            "--format", format, "--no-playlist", "--no-warnings", page.absoluteString,
        ], timeout: 60)
        guard let output else { return .failure(.timedOut) }
        guard output.status == 0 else {
            let reason = output.stderr.split(separator: "\n").last.map(String.init) ?? "結束代碼 \(output.status)"
            return .failure(.failed(reason))
        }
        // A field yt-dlp does not have is printed as "NA".
        let lines = output.stdout.split(separator: "\n").map(String.init)
        let url = lines.dropFirst()
            .compactMap { URL(string: $0) }
            .first { $0.scheme?.hasPrefix("http") == true }
        guard let url else { return .failure(.noStream) }
        return .success(Stream(url: url, liveStatus: lines.first ?? "NA"))
    }

    // MARK: - Updating

    /// Updates yt-dlp in the background when the last update was more than a day ago.
    func updateIfDue() {
        queue.async { [self] in
            updateLock.lock()
            defer { updateLock.unlock() }
            guard locate() != nil, shouldUpdate(after: Self.updateInterval) else { return }
            if updateNow() {
                DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
            }
        }
    }

    /// Updates right away. `completion` runs on the main thread with whether it worked.
    func update(completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            updateLock.lock()
            let succeeded = updateNow()
            updateLock.unlock()
            DispatchQueue.main.async {
                if succeeded {
                    NotificationCenter.default.post(name: Self.didChange, object: nil)
                }
                completion(succeeded)
            }
        }
    }

    private func shouldUpdate(after interval: TimeInterval) -> Bool {
        Date().timeIntervalSince1970 - defaults.double(forKey: "ytdlpLastUpdate") > interval
    }

    /// How to update depends on how yt-dlp was installed. Returns false when it could not be updated.
    @discardableResult
    private func updateNow() -> Bool {
        guard let tool = locate() else { return false }
        defaults.set(Date().timeIntervalSince1970, forKey: "ytdlpLastUpdate")
        let resolved = tool.resolvingSymlinksInPath().path

        if tool == managedURL {
            // The standalone build replaces itself.
            guard let output = run(tool, ["--update"], timeout: 180) else {
                log("yt-dlp：更新逾時")
                return false
            }
            log("yt-dlp：\(output.stdout.split(separator: "\n").last.map(String.init) ?? "更新結束，代碼 \(output.status)")")
            return output.status == 0
        }
        if resolved.contains("/Cellar/") {
            // Installed with Homebrew, which is the only thing allowed to replace it.
            let brew = tool.deletingLastPathComponent().appendingPathComponent("brew")
            guard FileManager.default.isExecutableFile(atPath: brew.path) else {
                log("yt-dlp：是 Homebrew 安裝的，但找不到 brew，無法自動更新")
                return false
            }
            log("yt-dlp：執行 brew upgrade yt-dlp")
            guard let output = run(brew, ["upgrade", "yt-dlp"], timeout: 600) else {
                log("yt-dlp：brew 更新逾時")
                return false
            }
            log("yt-dlp：brew upgrade 結束，代碼 \(output.status)")
            return output.status == 0
        }
        log("yt-dlp：\(tool.path) 不是由本 app 或 Homebrew 安裝的，無法自動更新")
        return false
    }

    // MARK: - Installing

    /// Installs yt-dlp when there is none, at most once per launch. Called when a YouTube
    /// window finds nothing to look its stream up with.
    func installIfMissing() {
        guard locate() == nil, !installStarted else { return }
        installStarted = true
        install { _ in }
    }

    /// Downloads the official standalone build into this app's own folder.
    /// `completion` runs on the main thread with an error message, or nil on success.
    func install(completion: @escaping (String?) -> Void) {
        log("yt-dlp：從 GitHub 下載官方版本")
        let task = URLSession.shared.downloadTask(with: Self.downloadURL) { [self] file, response, error in
            var message: String?
            if let error {
                message = error.localizedDescription
            } else if (response as? HTTPURLResponse)?.statusCode != 200 {
                message = "下載失敗（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）"
            } else if let file {
                do {
                    let manager = FileManager.default
                    try manager.createDirectory(at: managedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? manager.removeItem(at: managedURL)
                    try manager.moveItem(at: file, to: managedURL)
                    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: managedURL.path)
                    defaults.set(Date().timeIntervalSince1970, forKey: "ytdlpLastUpdate")
                    log("yt-dlp：已安裝到 \(managedURL.path)")
                } catch {
                    message = error.localizedDescription
                }
            }
            if let message {
                log("yt-dlp：安裝失敗：\(message)")
            }
            DispatchQueue.main.async {
                if message == nil {
                    NotificationCenter.default.post(name: Self.didChange, object: nil)
                }
                completion(message)
            }
        }
        task.resume()
    }

    // MARK: - Running

    private struct Output {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    /// Runs a tool and waits for it. Returns nil when it had to be stopped after `timeout` seconds.
    private func run(_ tool: URL, _ arguments: [String], timeout: TimeInterval) -> Output? {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        // Apps start with a bare PATH; yt-dlp looks there for the helpers it needs (a JavaScript runtime, ffmpeg).
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        // Read both pipes while the tool runs, or a full pipe would block it forever.
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        for (pipe, isError) in [(stdout, false), (stderr, true)] {
            group.enter()
            DispatchQueue.global().async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if isError { errData = data } else { outData = data }
                group.leave()
            }
        }
        do {
            try process.run()
        } catch {
            return Output(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        let timer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        process.waitUntilExit()
        let timedOut = timer.isCancelled == false && process.terminationReason == .uncaughtSignal
        timer.cancel()
        group.wait()
        if timedOut { return nil }
        return Output(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}
