import CryptoKit
import Foundation
import StreamSource

enum YTDLPError: Error, LocalizedError {
    case notInstalled
    case failed(String)
    case timedOut
    case noStream

    var errorDescription: String? {
        switch self {
        case .notInstalled: L("沒有安裝 yt-dlp")
        case .failed(let message): L("yt-dlp 失敗：%@", message)
        case .timedOut: L("yt-dlp 太久沒有回應")
        case .noStream: L("yt-dlp 沒有回傳可播放的網址")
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
    /// Only one update at a time. Held for as long as it takes, which can be minutes, so
    /// it is only ever waited for on `queue`.
    private let updateLock = NSLock()
    /// Guards the three below, and is never held for long: the main thread takes it too.
    private let stateLock = NSLock()
    private var installStarted = false
    private var installing = false
    /// How many updates have worked, for a lookup to tell that one did while it ran.
    private var updates = 0
    /// Posted on the main thread after yt-dlp was installed or updated, so YouTube windows can try it.
    static let didChange = Notification.Name("PortholeYTDLPDidChange")
    private static let updateInterval: TimeInterval = 24 * 3600
    /// After a failed lookup, an update is only tried again after this long.
    private static let retryUpdateInterval: TimeInterval = 3600
    private static let assetName = "yt-dlp_macos"
    private static let releases = URL(string: "https://github.com/yt-dlp/yt-dlp/releases")!

    /// Where the copy installed by this app lives. A test build outside the app bundle gets its own folder.
    let managedURL = AppFolder.url.appendingPathComponent("bin/yt-dlp")

    /// The yt-dlp to use: this app's own copy first, then one installed on the system.
    func locate() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [managedURL.path, "/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "\(home)/.local/bin/yt-dlp"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    var isManaged: Bool { locate() == managedURL }

    /// The version of the yt-dlp in use, asked from the tool itself, since Homebrew may have
    /// replaced it. `completion` runs on the main thread, with nil when it cannot be told.
    func version(completion: @escaping (String?) -> Void) {
        queue.async { [self] in
            var version: String?
            if let tool = locate() { version = self.version(of: tool) }
            DispatchQueue.main.async { [version] in completion(version) }
        }
    }

    /// Asks the tool and waits for the answer: call on `queue`.
    private func version(of tool: URL) -> String? {
        guard let output = run(tool, ["--version"], timeout: 60), output.status == 0 else { return nil }
        return output.stdout.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    // MARK: - Stream lookup

    /// Looks up the stream URL of a YouTube page. `completion` runs on the main thread.
    /// When the lookup fails and yt-dlp has not been updated lately, it is updated and tried once more.
    func streamURL(for page: URL, completion: @escaping (Result<Stream, YTDLPError>) -> Void) {
        queue.async { [self] in
            let before = stateLock.withLock { updates }
            var result = lookUp(page)
            if case .failure(let error) = result {
                // Several windows may fail at once; only the first one updates, the others wait and retry.
                updateLock.lock()
                var updated = stateLock.withLock { updates } != before
                if !updated, shouldUpdate(after: Self.retryUpdateInterval) {
                    log(L("yt-dlp：%@，先更新再試一次", error.localizedDescription))
                    updated = updateNow() == .updated
                }
                updateLock.unlock()
                if updated {
                    result = lookUp(page)
                }
            }
            DispatchQueue.main.async { [self] in
                if case .success(let found) = result, !found.isOffAir {
                    remember(found, for: page)
                }
                completion(result)
            }
        }
    }

    // MARK: Lookups kept between launches (main thread)

    private lazy var lookups: [String: CachedStream] = Preferences.streamLookups
        .flatMap { try? JSONDecoder().decode([String: CachedStream].self, from: $0) } ?? [:]

    /// The stream last looked up for a page, if its address has not run out. Looking one
    /// up takes several seconds; this is there at once, and playing it shows whether it still works.
    func rememberedStream(for page: URL) -> Stream? {
        guard let kept = lookups[page.absoluteString], kept.isUsable(at: Date()) else { return nil }
        return Stream(url: kept.url, liveStatus: kept.liveStatus)
    }

    /// Call when a remembered stream did not play, or a fresh lookup is wanted.
    func forgetStream(for page: URL) {
        guard lookups.removeValue(forKey: page.absoluteString) != nil else { return }
        saveLookups()
    }

    private func remember(_ stream: Stream, for page: URL) {
        let now = Date()
        // Addresses that have run out are of no use to anyone.
        lookups = lookups.filter { $0.value.isUsable(at: now) }
        lookups[page.absoluteString] = CachedStream(url: stream.url, liveStatus: stream.liveStatus, now: now)
        saveLookups()
    }

    private func saveLookups() {
        Preferences.streamLookups = try? JSONEncoder().encode(lookups)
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
        /// What the channel calls itself, when yt-dlp tells.
        var channel: String?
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
            "--print", "%(id)s\t%(live_status)s\t%(playlist_channel)s\t%(title)s", streamsPage.absoluteString,
        ], timeout: 60)
        guard let output else { return .failure(.timedOut) }
        guard output.status == 0 else {
            let reason = output.stderr.split(separator: "\n").last.map(String.init) ?? L("結束代碼 %@", output.status)
            return .failure(.failed(reason))
        }
        return .success(output.stdout.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, fields[1] == "is_live" else { return nil }
            return LiveStream(
                id: String(fields[0]), title: String(fields[3]),
                channel: fields[2].isEmpty || fields[2] == "NA" ? nil : String(fields[2])
            )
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
            let reason = output.stderr.split(separator: "\n").last.map(String.init) ?? L("結束代碼 %@", output.status)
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
            if updateNow() == .updated {
                DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
            }
        }
    }

    /// What came of an update. Only a new version is a reason to look streams up again.
    private enum UpdateOutcome { case updated, alreadyCurrent, failed }

    /// Updates right away. `completion` runs on the main thread with false when it failed;
    /// being up to date already is not a failure.
    func update(completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            updateLock.lock()
            let outcome = updateNow()
            updateLock.unlock()
            DispatchQueue.main.async {
                if outcome == .updated {
                    NotificationCenter.default.post(name: Self.didChange, object: nil)
                }
                completion(outcome != .failed)
            }
        }
    }

    private func shouldUpdate(after interval: TimeInterval) -> Bool {
        -Preferences.ytdlpLastUpdate.timeIntervalSinceNow > interval
    }

    /// How to update depends on how yt-dlp was installed.
    private func updateNow() -> UpdateOutcome {
        guard let tool = locate() else { return .failed }
        Preferences.ytdlpLastUpdate = Date()
        let resolved = tool.resolvingSymlinksInPath().path

        if tool == managedURL {
            return updateManaged()
        }
        if resolved.contains("/Cellar/") {
            // Installed with Homebrew, which is the only thing allowed to replace it.
            let brew = tool.deletingLastPathComponent().appendingPathComponent("brew")
            guard FileManager.default.isExecutableFile(atPath: brew.path) else {
                log(L("yt-dlp：是 Homebrew 安裝的，但找不到 brew，無法自動更新"))
                return .failed
            }
            let before = version(of: tool)
            log(L("yt-dlp：執行 brew upgrade yt-dlp"))
            guard let output = run(brew, ["upgrade", "yt-dlp"], timeout: 600) else {
                log(L("yt-dlp：brew 更新逾時"))
                return .failed
            }
            log(L("yt-dlp：brew upgrade 結束，代碼 %@", output.status))
            guard output.status == 0 else { return .failed }
            // It also succeeds when there was nothing to upgrade.
            if let before, version(of: tool) == before { return .alreadyCurrent }
            stateLock.withLock { updates += 1 }
            return .updated
        }
        log(L("yt-dlp：%@ 不是由本 app 或 Homebrew 安裝的，無法自動更新", tool.path))
        return .failed
    }

    /// Updates this app's own copy the way it was installed: the old one stays in use until the
    /// new one is there, checked and working. Call on `queue`, holding `updateLock`.
    private func updateManaged() -> UpdateOutcome {
        guard let latest = latestTag() else {
            log(L("yt-dlp：查不到最新版本，沒有更新"))
            return .failed
        }
        if let current = version(of: managedURL), Self.isCurrent(current, latest: latest) {
            log(L("yt-dlp：%@ 已經是最新版", current))
            return .alreadyCurrent
        }
        do {
            try download(tag: latest)
            return .updated
        } catch {
            log(L("yt-dlp：更新失敗，繼續用原本的版本：%@", error.localizedDescription))
            return .failed
        }
    }

    /// Whether a version, such as "2026.12.12", is the latest release or something newer.
    static func isCurrent(_ version: String, latest: String) -> Bool {
        version.compare(latest, options: .numeric) != .orderedAscending
    }

    // MARK: - Installing

    /// Installs yt-dlp when there is none, at most once per launch. Called when a YouTube
    /// window finds nothing to look its stream up with.
    func installIfMissing() {
        stateLock.lock()
        let first = !installStarted
        installStarted = true
        stateLock.unlock()
        guard first else { return }
        queue.async { [self] in
            // An update takes the tool away for a moment: only what is missing after it is missing.
            guard updateLock.withLock({ locate() == nil }) else {
                stateLock.withLock { installStarted = false }
                return
            }
            install { _ in }
        }
    }

    /// Downloads the official standalone build into this app's own folder, and keeps it only
    /// if it matches the checksum published with the release.
    /// `completion` runs on the main thread with an error message, or nil on success.
    func install(completion: @escaping (String?) -> Void) {
        // One install at a time: the automatic one and the button in the settings may meet.
        stateLock.lock()
        let busy = installing
        installing = true
        stateLock.unlock()
        guard !busy else {
            return DispatchQueue.main.async { completion(L("yt-dlp 正在安裝中")) }
        }
        queue.async { [self] in
            var message: String?
            do {
                // Not while an update is doing the same.
                try updateLock.withLock { try download(tag: latestTag()) }
                Preferences.ytdlpLastUpdate = Date()
            } catch {
                message = error.localizedDescription
                log(L("yt-dlp：安裝失敗：%@", error.localizedDescription))
            }
            stateLock.withLock { installing = false }
            DispatchQueue.main.async { [message] in
                if message == nil {
                    NotificationCenter.default.post(name: Self.didChange, object: nil)
                }
                completion(message)
            }
        }
    }

    private struct DownloadError: LocalizedError {
        var errorDescription: String?
    }

    /// Downloads a release, checks it, tries it, and only then puts it where the tool lives, in
    /// one step: a lookup at that moment runs either the old tool or the new one, never a missing
    /// or half-written file. Call on `queue`, holding `updateLock`.
    ///
    /// The checksums and the tool are taken from the same tag. Asking for "latest" twice could
    /// straddle a new release, and the checksum would then be for a different file.
    private func download(tag: String?) throws {
        log(L("yt-dlp：從 GitHub 下載官方版本"))
        let manager = FileManager.default
        let folder = managedURL.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Left behind if the app quit in the middle of an earlier one.
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(Self.stagedPrefix) {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
        // Staged in the same folder, so the final step is a rename on one volume.
        let staged = folder.appendingPathComponent(Self.stagedPrefix + UUID().uuidString)
        let sums = folder.appendingPathComponent(Self.stagedPrefix + UUID().uuidString)
        defer {
            try? manager.removeItem(at: staged)
            try? manager.removeItem(at: sums)
        }

        let base = tag.map { Self.releases.appendingPathComponent("download").appendingPathComponent($0) }
            ?? Self.releases.appendingPathComponent("latest/download")
        try fetch(base.appendingPathComponent("SHA2-256SUMS"), to: sums)
        guard let text = try? String(contentsOf: sums, encoding: .utf8),
              let expected = Self.checksum(for: Self.assetName, in: text) else {
            throw DownloadError(errorDescription: L("讀不到官方的校驗碼，沒有安裝"))
        }
        try fetch(base.appendingPathComponent(Self.assetName), to: staged)
        let actual = try Self.sha256(of: staged)
        guard actual == expected else {
            throw DownloadError(errorDescription: L("下載的檔案和官方校驗碼不符，沒有安裝"))
        }
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        // The right file may still not run here, on a macOS it no longer supports.
        guard run(staged, ["--version"], timeout: 120)?.status == 0 else {
            throw DownloadError(errorDescription: L("下載的版本在這台 Mac 上無法執行，沒有安裝"))
        }
        guard rename(staged.path, managedURL.path) == 0 else {
            throw DownloadError(errorDescription: String(cString: strerror(errno)))
        }
        stateLock.withLock { updates += 1 }
        log(L("yt-dlp：%@ 校驗碼相符（SHA-256 %@…），已安裝到 %@", tag ?? L("最新版"), actual.prefix(12), managedURL.path))
    }

    private static let stagedPrefix = ".yt-dlp."

    /// For the downloads, which are waited for: one that only trickles in is given up.
    private static let downloads: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration)
    }()

    /// The tag of the latest release, read from where GitHub sends a request for "latest".
    /// Nil when it cannot be told. Waits for the answer: call on `queue`.
    private func latestTag() -> String? {
        var request = URLRequest(url: Self.releases.appendingPathComponent("latest"))
        request.httpMethod = "HEAD"
        var tag: String?
        let done = DispatchSemaphore(value: 0)
        Self.downloads.dataTask(with: request) { _, response, _ in
            tag = response?.url.flatMap(Self.tag(inReleasePage:))
            done.signal()
        }.resume()
        done.wait()
        return tag
    }

    /// "…/releases/tag/2026.12.12" → "2026.12.12".
    static func tag(inReleasePage url: URL) -> String? {
        let parts = url.pathComponents
        guard url.scheme == "https", url.host == "github.com", parts.count >= 2, parts[parts.count - 2] == "tag",
              let tag = parts.last, tag.first?.isNumber == true,
              tag.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
        return tag
    }

    /// Downloads to a file, and waits for it: call on `queue`.
    private func fetch(_ url: URL, to destination: URL) throws {
        var problem: Error?
        let done = DispatchSemaphore(value: 0)
        Self.downloads.downloadTask(with: url) { file, response, error in
            defer { done.signal() }
            if let error {
                problem = error
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let file else {
                problem = DownloadError(errorDescription: L("下載失敗（HTTP %@）", status))
                return
            }
            // The download goes away when this returns.
            do { try FileManager.default.moveItem(at: file, to: destination) } catch { problem = error }
        }.resume()
        done.wait()
        if let problem { throw problem }
    }

    /// The checksum listed for a file in a `SHA2-256SUMS` text: lines of "<hex>  <name>".
    static func checksum(for name: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1].trimmingCharacters(in: ["*"]) == name,
                  parts[0].count == 64, parts[0].allSatisfy(\.isHexDigit) else { continue }
            return parts[0].lowercased()
        }
        return nil
    }

    /// A short digest of a text, for filing something under a secret without keeping the secret.
    static func digest(of text: String) -> String {
        String(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Running

    /// Where yt-dlp looks for its helpers: the usual places for Homebrew and for JavaScript
    /// runtimes installed in the home folder, then whatever the app was started with.
    static func searchPath(home: String, inherited: String?) -> String {
        var folders = [
            "/opt/homebrew/bin", "/usr/local/bin",
            "\(home)/.deno/bin", "\(home)/.bun/bin", "\(home)/.local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        for folder in (inherited ?? "").split(separator: ":").map(String.init) where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders.joined(separator: ":")
    }

    /// A long channel's list takes a few megabytes.
    private static let largestOutput = 64 << 20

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
        environment["PATH"] = Self.searchPath(home: NSHomeDirectory(), inherited: environment["PATH"])
        process.environment = environment
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        // Read both pipes while the tool runs, or a full pipe would block it forever.
        let lock = NSLock()
        var outData = Data()
        var errData = Data()
        var didTimeOut = false
        let group = DispatchGroup()
        for (pipe, isError) in [(stdout, false), (stderr, true)] {
            group.enter()
            DispatchQueue.global().async {
                // Read to the end whatever comes, but keep no more than any answer could need.
                var data = Data()
                while let chunk = try? pipe.fileHandleForReading.read(upToCount: 1 << 16), !chunk.isEmpty {
                    if data.count < Self.largestOutput { data.append(chunk) }
                }
                lock.lock()
                if isError { errData = data } else { outData = data }
                lock.unlock()
                group.leave()
            }
        }
        do {
            try process.run()
        } catch {
            return Output(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        let timer = DispatchWorkItem {
            lock.lock()
            didTimeOut = true
            lock.unlock()
            process.terminate()
            // A tool that will not go when asked is not asked a second time.
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        process.waitUntilExit()
        timer.cancel()
        // A helper the tool started may still hold the pipes open; do not wait for it forever.
        _ = group.wait(timeout: .now() + 5)
        lock.lock()
        defer { lock.unlock() }
        if didTimeOut { return nil }
        return Output(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}
