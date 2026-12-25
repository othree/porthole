import CryptoKit
import Foundation
import StreamSource

// MARK: - Client

/// Talks to the Protect integration API on the user's console: lists cameras, gets their
/// RTSPS addresses, and keeps a subscription open for events.
final class ProtectClient: NSObject, URLSessionTaskDelegate, URLSessionWebSocketDelegate {
    static let shared = ProtectClient()
    /// Posted on the main queue with a `ProtectEvent` as the object.
    static let eventArrived = Notification.Name("PortholeProtectEvent")
    /// Posted on the main queue when the cameras or the connection's state changed.
    static let changed = Notification.Name("PortholeProtectChanged")

    /// Read from URLSession's own queue and the task pool as well as the main thread, so behind a lock.
    private let accountLock = NSLock()
    private var storedAccount = ProtectAccountFile.read()
    private(set) var account: ProtectAccount {
        get { accountLock.withLock { storedAccount } }
        set { accountLock.withLock { storedAccount = newValue } }
    }
    /// The console showed a certificate other than the one remembered. Set from URLSession's queue.
    private var storedMismatch = false
    private(set) var certificateMismatch: Bool {
        get { accountLock.withLock { storedMismatch } }
        set { accountLock.withLock { storedMismatch = newValue } }
    }
    /// The cameras as last listed.
    private(set) var cameras: [ProtectCamera] = []
    /// What went wrong last; nil while all is well.
    private(set) var problem: String?
    private(set) var listening = false

    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    private var socket: URLSessionWebSocketTask?
    /// Protect's stream names, to tell which camera a window shows.
    private var cameraByToken: [String: String] = [:]
    private var retryDelay: TimeInterval = 5
    private var retry: DispatchWorkItem?
    /// Events already passed on, with the kinds they had, so an update only adds what is new.
    private var seen: [String: Set<ProtectEventKind>] = [:]
    /// The order events were first seen in, so the oldest are forgotten first.
    private var seenOrder: [String] = []
    private var generation = 0
    /// The console refused the key. No more tries until the account changes or the user reconnects.
    private var refused = false
    private var pingTimer: Timer?

    func setAccount(_ new: ProtectAccount) {
        // Saving again after the certificate changed is how a new one is accepted.
        guard new != account || certificateMismatch else { return }
        certificateMismatch = false
        account = new
        ProtectAccountFile.write(new)
        cameras = []
        cameraByToken = [:]
        seen = [:]
        seenOrder = []
        problem = nil
        restart()
    }

    // MARK: Requests

    private func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        // One reading, so a change of account cannot mix one console's address with another's key.
        let account = self.account
        guard account.isSet else { throw ProtectError.notSet }
        guard let base = account.baseURL else { throw ProtectError.badAddress }
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 10)
        request.httpMethod = method
        request.setValue(account.apiKey.trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "X-API-KEY")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw ProtectError.unauthorized }
        guard (200..<300).contains(code) else { throw ProtectError.status(code) }
        return data
    }

    func fetchCameras() async throws -> [ProtectCamera] {
        let asked = account
        let data = try await request("cameras")
        guard let list = try? JSONDecoder().decode([ProtectCamera].self, from: data) else { throw ProtectError.unreadable }
        let sorted = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        await MainActor.run {
            // An answer from an account that has since been replaced is not kept.
            if asked == account { cameras = sorted }
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
        return sorted
    }

    /// The addresses a camera has now, without turning any on.
    func existingStreams(of camera: String) async throws -> ProtectStreams {
        let data = try await request("cameras/\(camera)/rtsps-stream")
        guard let streams = try? JSONDecoder().decode(ProtectStreams.self, from: data) else { throw ProtectError.unreadable }
        return streams
    }

    /// High, medium and low addresses, turning on the ones that are off.
    func streams(of camera: String) async throws -> ProtectStreams {
        var streams = try await existingStreams(of: camera)
        let missing = streams.missing
        if !missing.isEmpty {
            let body = try JSONSerialization.data(withJSONObject: ["qualities": missing])
            let data = try await request("cameras/\(camera)/rtsps-stream", method: "POST", body: body)
            if let created = try? JSONDecoder().decode(ProtectStreams.self, from: data) {
                streams.high = streams.high ?? created.high
                streams.medium = streams.medium ?? created.medium
                streams.low = streams.low ?? created.low
            }
        }
        let found = streams
        await MainActor.run { remember(found, for: camera) }
        return found
    }

    private func remember(_ streams: ProtectStreams, for camera: String) {
        for token in streams.tokens { cameraByToken[token] = camera }
    }

    /// Which camera a window's address belongs to, if it is one of this console's streams.
    func camera(forAddress text: String) -> ProtectCamera? {
        // Read the way playback reads it: angle brackets, comment lines and names are taken care of.
        let sources: [StreamSource]
        switch StreamPlan.parse(text) {
        case .single(let source): sources = [source]
        case .list(let entries): sources = entries.map(\.source)
        default: sources = []
        }
        let tokens = sources.flatMap(\.cameraURLs).compactMap { ProtectStreams.token(in: $0.absoluteString) }
        guard let id = tokens.lazy.compactMap({ self.cameraByToken[$0] }).first else { return nil }
        return cameras.first { $0.id == id } ?? ProtectCamera(id: id, name: nil, state: nil)
    }

    /// Lists the cameras and learns their stream names. A newer connection's answer wins over this one's.
    private func learnCameras(generation: Int) async {
        do {
            let list = try await fetchCameras()
            for camera in list {
                if let streams = try? await existingStreams(of: camera.id) {
                    await MainActor.run {
                        if generation == self.generation { remember(streams, for: camera.id) }
                    }
                }
            }
            await MainActor.run { NotificationCenter.default.post(name: Self.changed, object: nil) }
        } catch {
            await MainActor.run {
                if generation == self.generation {
                    setProblem(certificateMismatch ? Self.mismatchText : error.localizedDescription)
                }
            }
        }
    }

    // MARK: Events

    /// Connects, or connects again with the current account. Does nothing without one.
    func restart() {
        stop()
        guard account.isSet else {
            NotificationCenter.default.post(name: Self.changed, object: nil)
            return
        }
        guard let base = account.baseURL,
              var parts = URLComponents(url: base.appendingPathComponent("subscribe/events"), resolvingAgainstBaseURL: false) else {
            return setProblem(ProtectError.badAddress.localizedDescription)
        }
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        guard let url = parts.url else { return }
        generation += 1
        refused = false
        let current = generation
        Task { await learnCameras(generation: current) }
        var request = URLRequest(url: url)
        request.setValue(account.apiKey.trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "X-API-KEY")
        let task = session.webSocketTask(with: request)
        socket = task
        task.resume()
        receive(on: task, generation: generation)
        log(L("Protect：連線到 %@", account.serverName ?? "?"))
    }

    func stop() {
        retry?.cancel()
        retry = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        listening = false
        pingTimer?.invalidate()
        pingTimer = nil
    }

    /// Tries again soon, waiting longer after each failure.
    func networkCameBack() {
        guard account.isSet, !listening, !refused else { return }
        retryDelay = 5
        restart()
    }

    /// The event connection was made the old way and may be dead without saying so.
    func networkChanged() {
        guard account.isSet, !refused else { return }
        log(L("Protect：網路換了，重新連線"))
        retryDelay = 5
        restart()
    }

    /// The console dropped the connection while the Mac slept, which only the next ping would
    /// tell; events until then would be missed.
    func didWake() {
        guard account.isSet, !refused else { return }
        log(L("Protect：電腦醒來，重新連線"))
        retryDelay = 5
        restart()
    }

    private func receive(on task: URLSessionWebSocketTask, generation: Int) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, generation == self.generation, self.socket === task else { return }
                switch result {
                case .success(let message):
                    self.opened(task)
                    switch message {
                    case .string(let text): self.handle(Data(text.utf8))
                    case .data(let data): self.handle(data)
                    @unknown default: break
                    }
                    self.receive(on: task, generation: generation)
                case .failure(let error):
                    self.lost(task, because: error)
                }
            }
        }
    }

    /// The subscription is open, which can be long before the first event on a quiet console.
    private func opened(_ task: URLSessionWebSocketTask) {
        guard socket === task, !listening else { return }
        listening = true
        retryDelay = 5
        setProblem(nil)
        log(L("Protect：事件連線已建立"))
        // A connection that died without a word (the console restarted, a router forgot it)
        // is only noticed by asking.
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self, weak task] _ in
            guard let task else { return }
            task.sendPing { error in
                guard let error else { return }
                DispatchQueue.main.async { self?.lost(task, because: error) }
            }
        }
        pingTimer?.tolerance = 5
    }

    private func lost(_ task: URLSessionWebSocketTask, because error: Error) {
        guard socket === task else { return }
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let unauthorized = code == 401 || code == 403
        let reason = unauthorized ? ProtectError.unauthorized.localizedDescription : error.localizedDescription
        task.cancel(with: .goingAway, reason: nil)
        socket = nil
        listening = false
        pingTimer?.invalidate()
        pingTimer = nil
        if certificateMismatch {
            // Trying again would only send the key toward whoever is answering.
            refused = true
            log(L("Protect：主控台的憑證跟上次不同，停止連線"))
            setProblem(Self.mismatchText)
            return
        }
        if unauthorized {
            // Trying again with the same key only fills the console's log.
            refused = true
            log(L("Protect：主控台拒絕了 API 金鑰，改好金鑰或按「重新連線」才會再試"))
            setProblem(reason)
            return
        }
        log(L("Protect：事件連線中斷（%@），%@ 秒後重試", reason, Int(retryDelay)))
        setProblem(reason)
        let again = DispatchWorkItem { [weak self] in self?.restart() }
        retry = again
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: again)
        retryDelay = min(retryDelay * 2, 300)
    }

    private func handle(_ data: Data) {
        guard var event = ProtectEvent.parse(data) else { return }
        let before = seen[event.id] ?? []
        let new = event.kinds.subtracting(before)
        if seen[event.id] == nil { seenOrder.append(event.id) }
        seen[event.id] = before.union(event.kinds)
        // Forget the oldest half, not all: an event still going on would fire again.
        if seenOrder.count > 500 {
            for id in seenOrder.prefix(250) { seen[id] = nil }
            seenOrder.removeFirst(250)
        }
        guard !new.isEmpty, event.end == nil || event.end! > Date().addingTimeInterval(-30) else { return }
        event.kinds = new
        let name = cameras.first { $0.id == event.camera }?.title ?? event.camera
        log(L("Protect：%@ %@", name, new.map(\.title).sorted().joined(separator: L("、"))))
        NotificationCenter.default.post(name: Self.eventArrived, object: event)
    }

    private func setProblem(_ text: String?) {
        problem = text
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // MARK: URLSessionDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        DispatchQueue.main.async { self.opened(webSocketTask) }
    }

    /// The API key goes along with a redirect, so only the console itself may be the one asked next.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.mayFollow(from: task.originalRequest?.url, to: request.url) ? request : nil)
    }

    static func mayFollow(from: URL?, to: URL?) -> Bool {
        guard let from, let to, let host = from.host?.lowercased(), host == to.host?.lowercased(),
              ["https", "wss"].contains(from.scheme?.lowercased()), ["https", "wss"].contains(to.scheme?.lowercased())
        else { return false }
        return (from.port ?? 443) == (to.port ?? 443)
    }

    static var mismatchText: String {
        L("主控台的憑證跟上次不同，已停止連線。確定主控台換過憑證（例如重設或更新後），再按「儲存並連線」接受新的憑證。")
    }

    /// The console signs its own certificate. It is accepted for the console's address only, and
    /// only while it is the one seen the first time.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let current = account
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let name = current.serverName, space.host.lowercased() == name.lowercased() else {
            return completionHandler(.performDefaultHandling, nil)
        }
        guard let fingerprint = Self.fingerprint(of: trust) else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        if let known = current.certificate, known != fingerprint {
            certificateMismatch = true
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        if current.certificate == nil {
            let learned: ProtectAccount? = accountLock.withLock {
                guard storedAccount == current, storedAccount.certificate == nil else { return nil }
                storedAccount.certificate = fingerprint
                return storedAccount
            }
            if let learned {
                ProtectAccountFile.write(learned)
                log(L("Protect：記住主控台的憑證"))
            }
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    /// SHA-256 of the server's own certificate, in hex.
    private static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let data = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
