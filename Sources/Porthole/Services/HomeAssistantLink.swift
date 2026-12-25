import Foundation
import MQTTKit

/// Keeps the connection to the broker and tells Home Assistant what changed.
final class HomeAssistantLink {
    static let shared = HomeAssistantLink()
    /// Posted on the main thread when the connection's state changes.
    static let changed = Notification.Name("PortholeHomeAssistantChanged")

    /// The windows as they are now, and what carries out a command. Set by the app.
    var windows: () -> [HomeAssistantWindow] = { [] }
    var perform: (HomeAssistantCommand) -> Void = { _ in }

    private(set) var account = HomeAssistantAccountFile.read()
    private(set) var connected = false
    /// Why there is no connection, in words.
    private(set) var problem: String?

    private var client: MQTTClient?
    private var retry: DispatchWorkItem?
    private var retryDelay: TimeInterval = 2
    /// Between tries when the broker answered and said no. Not given up on altogether: a broker
    /// that asks Home Assistant about its users turns everyone down while that is starting.
    private static let slowRetry: TimeInterval = 300
    /// The names last announced, and the states last sent, on this connection.
    private var announcedNames: [UUID: String]?
    private var sentStates: [UUID: HomeAssistantWindow] = [:]
    private var topics: HomeAssistantTopics { HomeAssistantTopics(node: account.node) }
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"

    func start() {
        guard account.isReady else { return }
        retryDelay = 2
        connect()
    }

    /// Keeps the account and connects with it. Turned off, or moved to another broker, the
    /// entities are taken out of Home Assistant first.
    func setAccount(enabled: Bool, host: String, username: String, password: String) {
        var new = account
        new.enabled = enabled
        new.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        new.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        new.password = password
        guard !new.isSame(as: account) || new.enabled != account.enabled else { return }
        if !new.enabled || new.endpoint?.host != account.endpoint?.host || new.endpoint?.port != account.endpoint?.port {
            withdraw()
            new.announced = account.announced
        }
        account = new
        HomeAssistantAccountFile.write(new)
        drop()
        start()
        announceChange()
    }

    /// Tries again at once: the network came back or changed, the Mac woke, or the person asked.
    func reconnect() {
        guard account.isReady else { return }
        drop()
        start()
    }

    /// Takes the entities out of Home Assistant and says goodbye.
    func withdraw(completion: (() -> Void)? = nil) {
        guard connected, let client else {
            completion?()
            return
        }
        for topic in account.announced { client.publish(MQTTMessage(topic: topic, text: "", retain: true)) }
        client.publish(MQTTMessage(topic: topics.status, text: "", retain: true))
        account.announced = []
        HomeAssistantAccountFile.write(account)
        self.client = nil
        connected = false
        client.disconnect(completion: completion)
    }

    /// Sends what changed since the last time. Called every second and after each command.
    func update() {
        guard connected, let client else { return }
        let windows = windows()
        let names = Dictionary(windows.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        if names != announcedNames {
            var wanted: [String: String] = [:]
            for window in windows { wanted.merge(topics.discovery(window, version: version)) { first, _ in first } }
            let kept = Set(wanted.keys).union(windows.map { topics.state($0.id) })
            // Noted before it is sent: should the app stop here, what was sent can still be taken back.
            let gone = account.announced.subtracting(kept)
            if account.announced != kept {
                account.announced = kept
                HomeAssistantAccountFile.write(account)
            }
            // An empty message takes the entity out.
            for topic in gone { client.publish(MQTTMessage(topic: topic, text: "", retain: true)) }
            for (topic, text) in wanted { client.publish(MQTTMessage(topic: topic, text: text, retain: true)) }
            announcedNames = names
            sentStates = sentStates.filter { names[$0.key] != nil }
        }
        for window in windows where sentStates[window.id] != window {
            sentStates[window.id] = window
            client.publish(MQTTMessage(topic: topics.state(window.id), text: topics.stateText(window), retain: true))
        }
    }

    // MARK: Connection

    private func connect() {
        guard let endpoint = account.endpoint else { return }
        // Should the connection be lost, the broker says so for us, and Home Assistant shows
        // the entities as unavailable.
        let client = MQTTClient(
            host: endpoint.host, port: endpoint.port, tls: endpoint.tls, clientID: account.node,
            username: account.username, password: account.password,
            will: MQTTMessage(topic: topics.status, text: "offline", retain: true)
        )
        client.onConnect = { [weak self] in self?.didConnect() }
        client.onMessage = { [weak self] in self?.received($0) }
        client.onEnd = { [weak self] in self?.didEnd($0) }
        self.client = client
        client.start()
    }

    private func didConnect() {
        connected = true
        problem = nil
        retryDelay = 2
        log(L("Home Assistant：已連上 MQTT broker"))
        client?.subscribe([topics.commands, HomeAssistantTopics.birth])
        announceAll()
        announceChange()
    }

    private func announceAll() {
        announcedNames = nil
        sentStates = [:]
        update()
        // Last, so nothing shows as available before its state is known.
        client?.publish(MQTTMessage(topic: topics.status, text: "online", retain: true))
    }

    private func received(_ message: MQTTMessage) {
        if message.topic == HomeAssistantTopics.birth {
            // Home Assistant started again and may have missed something.
            if message.text == "online" { announceAll() }
            return
        }
        guard let command = topics.command(message) else { return }
        perform(command)
        // Also when nothing came of it, so a switch in Home Assistant goes back to what is true.
        sentStates[command.window] = nil
        update()
    }

    private func didEnd(_ failure: MQTTClient.Failure) {
        let text = Self.text(failure)
        // Once for each reason, not for every try.
        if connected || problem != text { log(L("Home Assistant：%@", text)) }
        client = nil
        connected = false
        problem = text
        announceChange()
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (failure.needsAttention ? Self.slowRetry : retryDelay), execute: work)
        retryDelay = min(retryDelay * 2, 60)
    }

    private func drop() {
        retry?.cancel()
        retry = nil
        client?.disconnectQuietly(status: topics.status)
        client = nil
        connected = false
        problem = nil
    }

    private func announceChange() {
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private static func text(_ failure: MQTTClient.Failure) -> String {
        switch failure {
        case .refused: L("帳號或密碼不對")
        case .rejected(let code): L("broker 拒絕連線（代碼 %@）", code)
        case .notAllowed: L("這個帳號沒有訂閱主題的權限")
        case .timedOut: L("broker 沒有回應")
        case .notMQTT: L("對方不是 MQTT broker，請檢查主機和連接埠")
        case .closed: L("broker 關閉了連線")
        case .network(let reason): L("連不上 broker：%@", reason)
        }
    }
}

private extension MQTTClient.Failure {
    /// Trying again soon will hardly help: the settings, or the broker's, need a change.
    var needsAttention: Bool {
        switch self {
        case .refused, .notAllowed, .notMQTT: true
        // 3: the broker is there but cannot serve just now.
        case .rejected(let code): code != 3
        case .timedOut, .closed, .network: false
        }
    }
}

private extension MQTTClient {
    /// Closing properly keeps the broker from sending the will, so its message is sent first.
    func disconnectQuietly(status: String) {
        publish(MQTTMessage(topic: status, text: "offline", retain: true))
        disconnect()
    }
}
