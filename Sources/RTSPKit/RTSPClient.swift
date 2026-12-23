import CoreMedia
import Foundation
import Network

/// Plays one video track of an `rtsp://` URL. RTP is carried inside the RTSP connection
/// (TCP interleaved), so a single TCP connection is all that is needed.
///
/// Every callback runs on the client's private queue.
public final class RTSPClient: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case connecting
        case playing
        case stopped
        case failed(RTSPError)
    }

    public var onState: ((State) -> Void)?
    public var onVideoInfo: ((VideoInfo) -> Void)?
    public var onSampleBuffer: ((CMSampleBuffer) -> Void)?
    /// One line per handshake step, for a debug log. URLs are left out because they hold the stream's secret.
    public var onLog: ((String) -> Void)?

    private let queue = DispatchQueue(label: "porthole.rtsp")
    private let host: String
    private let port: UInt16
    /// The URL without credentials, as sent in requests.
    private let requestURL: String
    private let username: String?
    private let password: String?
    /// Seconds without any video before the stream counts as dead.
    private let mediaTimeout: TimeInterval = 10

    private var connection: NWConnection?
    private var parser = RTSPStreamParser()
    private var state: State = .idle
    private var cseq = 0
    private var pending: [Int: PendingRequest] = [:]
    private var session: String?
    private var sessionTimeout: TimeInterval = 60
    private var authenticator: RTSPAuthenticator?
    private var aggregateURL = ""
    private var rtpChannel: UInt8 = 0
    private var pipeline: RTPVideoPipeline?
    private var reportedInfo: VideoInfo?
    private var keepAlive: DispatchSourceTimer?
    private var watchdog: DispatchSourceTimer?
    /// When video last arrived, on a clock that a change of the system time does not move.
    private var lastMedia = ProcessInfo.processInfo.systemUptime
    private var loggedWaiting = false
    /// How long to wait for the connection, the permission prompt included, before giving up on this attempt.
    private static let connectTimeout: TimeInterval = 30

    private struct PendingRequest {
        var method: String
        var url: String
        var headers: [(String, String)]
        /// Whether the request carried credentials.
        var sentWithAuth: Bool
        /// How many times it was sent again after a 401.
        var authRetries: Int
        var completion: (RTSPResponse) -> Void
    }

    public init(url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "rtsp",
              let host = components.host, !host.isEmpty
        else { throw RTSPError.invalidURL }
        // A port that does not fit is a mistake in the address, not a reason to crash.
        guard let port = UInt16(exactly: components.port ?? 554), port > 0 else { throw RTSPError.invalidURL }
        self.host = host
        self.port = port
        self.username = components.user
        self.password = components.password
        var stripped = components
        stripped.user = nil
        stripped.password = nil
        guard let requestURL = stripped.string else { throw RTSPError.invalidURL }
        self.requestURL = requestURL
    }

    public func start() {
        queue.async { self.connect() }
    }

    /// Stops playback. No callbacks fire after `.stopped`.
    public func stop() {
        queue.async {
            guard self.state != .stopped else { return }
            if self.session != nil, self.connection?.state == .ready {
                self.send("TEARDOWN", url: self.aggregateURL) { _ in }
            }
            self.finish(.stopped)
        }
    }

    /// Asks the pipeline to wait for the next keyframe, after the decoder was flushed.
    public func requireKeyframe() {
        queue.async { self.pipeline?.requireKeyframe() }
    }

    // MARK: - Connection

    private func connect() {
        guard state == .idle else { return }
        setState(.connecting)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        let parameters = NWParameters(tls: nil, tcp: tcp)
        guard let port = NWEndpoint.Port(rawValue: port) else {
            return finish(.failed(.invalidURL))
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] newState in
            guard let self, self.connection === connection else { return }
            switch newState {
            case .ready:
                self.onLog?(L("TCP 已連上 %@:%@", self.host, self.port))
                self.receive(on: connection)
                self.sendOptions()
            case .waiting(let error):
                // Not final: the network may come back, and this is also where the connection
                // sits while macOS asks the user to allow access to the local network.
                // The time limit below ends the wait.
                if !self.loggedWaiting {
                    self.loggedWaiting = true
                    self.onLog?(L("等待網路：%@（第一次連線時可能在等「區域網路」授權）", error.localizedDescription))
                }
            case .failed(let error):
                self.finish(.failed(.connection(error.localizedDescription)))
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.connectTimeout) { [weak self] in
            guard let self, self.connection === connection, self.state != .playing else { return }
            // Connected but the camera never finished answering is as good as not connected.
            let text = connection.state == .ready ? L("%@:%@ 沒有回應", self.host, self.port) : L("連不上 %@:%@", self.host, self.port)
            self.finish(.failed(.connection(text)))
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === connection else { return }
            if let data, !data.isEmpty {
                self.parser.append(data)
                do {
                    while let message = try self.parser.next() {
                        self.handle(message)
                        guard self.connection === connection else { return }
                    }
                } catch {
                    return self.finish(.failed(.malformed("\(error)")))
                }
            }
            if let error {
                return self.finish(.failed(.connection(error.localizedDescription)))
            }
            if isComplete {
                return self.finish(.failed(.connection(L("攝影機關閉了連線"))))
            }
            self.receive(on: connection)
        }
    }

    private func handle(_ message: RTSPInbound) {
        switch message {
        case .interleaved(let channel, let payload):
            guard channel == rtpChannel, let pipeline else { return }
            let buffers = pipeline.push(rtpPacket: payload)
            guard !buffers.isEmpty else { return }
            lastMedia = ProcessInfo.processInfo.systemUptime
            if let info = pipeline.videoInfo, info != reportedInfo {
                reportedInfo = info
                onVideoInfo?(info)
            }
            for buffer in buffers {
                onSampleBuffer?(buffer)
            }
        case .response(let response):
            guard let cseq = response.cseq, let request = pending.removeValue(forKey: cseq) else { return }
            handle(response, for: request)
        case .serverRequest:
            break
        }
    }

    private func handle(_ response: RTSPResponse, for request: PendingRequest) {
        onLog?("← \(request.method) \(response.statusCode) \(response.reason)")
        if response.statusCode == 401 {
            // A request sent without credentials gets one try with them. One sent with
            // credentials is tried again only when the server says its nonce went stale,
            // which cameras do from time to time; anything else means the password is wrong.
            let challenges = response.all("www-authenticate")
            let stale = RTSPAuthenticator.isStale(challenges)
            guard request.authRetries < 2, !request.sentWithAuth || stale,
                  let username, let password,
                  let authenticator = RTSPAuthenticator(username: username, password: password, challenges: challenges)
            else { return finish(.failed(.authenticationFailed)) }
            self.authenticator = authenticator
            send(request.method, url: request.url, headers: request.headers,
                 authRetries: request.authRetries + 1, completion: request.completion)
            return
        }
        // Keep-alives and TEARDOWN may fail without ending the stream.
        guard (200..<300).contains(response.statusCode) || state == .playing else {
            return finish(.failed(.server(
                method: request.method, status: response.statusCode, reason: response.reason
            )))
        }
        request.completion(response)
    }

    // MARK: - Handshake

    private func sendOptions() {
        send("OPTIONS", url: requestURL) { [weak self] _ in self?.sendDescribe() }
    }

    private func sendDescribe() {
        send("DESCRIBE", url: requestURL, headers: [("Accept", "application/sdp")]) { [weak self] response in
            guard let self else { return }
            let description = SDPDescription(String(decoding: response.body, as: UTF8.self))
            guard let track = description.video else {
                return self.finish(.failed(.noVideoTrack))
            }
            self.pipeline = RTPVideoPipeline(track: track)
            self.onLog?(L("SDP：%@，payload type %@，參數組 %@ 個", track.codec.rawValue, track.payloadType, track.parameterSets.count))
            if !description.audioFormats.isEmpty {
                self.onLog?(L("SDP：有聲音（%@），目前不播放", description.audioFormats.joined(separator: L("、"))))
            }

            let base = response.headers["content-base"] ?? response.headers["content-location"] ?? self.requestURL
            self.aggregateURL = Self.resolve(description.sessionControl, against: base)
            let trackURL = Self.resolve(track.control, against: base)
            self.sendSetup(trackURL)
        }
    }

    private func sendSetup(_ trackURL: String) {
        let transport = ("Transport", "RTP/AVP/TCP;unicast;interleaved=0-1")
        send("SETUP", url: trackURL, headers: [transport]) { [weak self] response in
            guard let self else { return }
            // Session: 12345678;timeout=60
            if let value = response.headers["session"] {
                let parts = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                self.session = parts.first
                if let timeout = parts.first(where: { $0.lowercased().hasPrefix("timeout=") }),
                   let seconds = TimeInterval(timeout.dropFirst("timeout=".count)) {
                    self.sessionTimeout = seconds
                }
            }
            // Transport: RTP/AVP/TCP;unicast;interleaved=0-1
            if let value = response.headers["transport"],
               let field = value.split(separator: ";").first(where: { $0.lowercased().hasPrefix("interleaved=") }),
               let channel = UInt8(field.dropFirst("interleaved=".count).split(separator: "-").first ?? "") {
                self.rtpChannel = channel
            }
            self.sendPlay()
        }
    }

    private func sendPlay() {
        send("PLAY", url: aggregateURL, headers: [("Range", "npt=0.000-")]) { [weak self] _ in
            guard let self else { return }
            self.lastMedia = ProcessInfo.processInfo.systemUptime
            self.setState(.playing)
            self.startTimers()
        }
    }

    /// Joins a control attribute from the SDP with the base URL.
    ///
    /// A relative control is appended to the base, query and all, which is what ffmpeg and
    /// live555 do and so what cameras are built to accept; strict URL resolution would
    /// replace the last path segment instead. A control that starts with "/" is a path on
    /// the same server.
    static func resolve(_ control: String?, against base: String) -> String {
        // A space would end the address in the request line.
        let control = control?.filter { !$0.isNewline }.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "\t", with: "%09")
        guard let control, !control.isEmpty, control != "*" else { return base }
        if control.lowercased().hasPrefix("rtsp://") { return control }
        if control.hasPrefix("/") {
            guard var components = URLComponents(string: base) else { return base }
            let parts = control.split(separator: "?", maxSplits: 1)
            components.percentEncodedPath = parts.first.map(String.init) ?? "/"
            components.percentEncodedQuery = parts.count > 1 ? String(parts[1]) : nil
            return components.string ?? base
        }
        return base.hasSuffix("/") ? base + control : base + "/" + control
    }

    // MARK: - Requests

    private func send(
        _ method: String, url: String, headers: [(String, String)] = [],
        authRetries: Int = 0, completion: @escaping (RTSPResponse) -> Void
    ) {
        guard let connection else { return }
        cseq += 1
        var lines = ["\(method) \(url) RTSP/1.0", "CSeq: \(cseq)", "User-Agent: Porthole"]
        if let session {
            lines.append("Session: \(session)")
        }
        if let authenticator {
            lines.append("Authorization: " + authenticator.header(method: method, uri: url, requestCount: cseq))
        }
        for (name, value) in headers {
            lines.append("\(name): \(value)")
        }
        pending[cseq] = PendingRequest(
            method: method, url: url, headers: headers,
            sentWithAuth: authenticator != nil, authRetries: authRetries, completion: completion
        )
        onLog?("→ \(method)")
        // Session ids, nonces and controls come from the server: a line break in one must not start a header.
        let text = lines.map { $0.filter { $0 != "\r" && $0 != "\n" } }.joined(separator: "\r\n") + "\r\n\r\n"
        connection.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, self.connection === connection, let error else { return }
            self.finish(.failed(.connection(error.localizedDescription)))
        })
    }

    // MARK: - Timers

    private func startTimers() {
        // The server drops the session unless it hears from the client within the timeout.
        let interval = max(5, min(sessionTimeout / 2, 25))
        let keepAlive = DispatchSource.makeTimerSource(queue: queue)
        keepAlive.schedule(deadline: .now() + interval, repeating: interval)
        keepAlive.setEventHandler { [weak self] in
            guard let self, self.state == .playing else { return }
            // A camera that never answers keep-alives would otherwise collect them forever.
            self.pending = self.pending.filter { $0.value.method != "OPTIONS" }
            self.send("OPTIONS", url: self.aggregateURL) { _ in }
        }
        keepAlive.resume()
        self.keepAlive = keepAlive

        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        watchdog.schedule(deadline: .now() + 2, repeating: 2)
        watchdog.setEventHandler { [weak self] in
            guard let self, self.state == .playing else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastMedia > self.mediaTimeout {
                self.finish(.failed(.timeout))
            }
        }
        watchdog.resume()
        self.watchdog = watchdog
    }

    // MARK: - State

    private func setState(_ newState: State) {
        guard state != newState else { return }
        state = newState
        onState?(newState)
    }

    /// Ends the session with a final state and releases the connection.
    private func finish(_ final: State) {
        switch state {
        case .stopped, .failed: return
        default: break
        }
        keepAlive?.cancel()
        keepAlive = nil
        watchdog?.cancel()
        watchdog = nil
        pending.removeAll()
        let connection = self.connection
        self.connection = nil
        // Give a TEARDOWN that was just queued a moment to leave.
        queue.asyncAfter(deadline: .now() + 0.2) { connection?.cancel() }
        setState(final)
    }
}
