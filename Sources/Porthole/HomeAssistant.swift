import Foundation
import MQTTKit

// Lets Home Assistant see and control the windows, through its MQTT broker. The app connects
// out to the broker, so nothing on this Mac listens for connections.

/// The broker and the user to connect as.
struct HomeAssistantAccount: Codable, Equatable {
    var enabled = false
    /// A name or address, with or without a port.
    var host = ""
    var username = ""
    var password = ""
    /// Tells this Mac's copy apart from others on the same broker. Made up, so it says nothing about the Mac.
    var node = "porthole_" + UUID().uuidString.prefix(8).lowercased()
    /// The topics Home Assistant was told of, to take back when their window is gone,
    /// even one removed while the broker could not be reached.
    var announced: Set<String> = []

    var isReady: Bool { enabled && endpoint != nil }

    /// The same broker and user; what was announced is not part of what the person set.
    func isSame(as other: Self) -> Bool {
        host == other.host && username == other.username && password == other.password
    }

    /// Reads what a person may type or paste: `192.168.0.2`, `ha.local:1883`, or Home Assistant's own web address.
    /// `mqtts://`, or the port kept for it, means an encrypted connection: the password must not go out in the open.
    var endpoint: (host: String, port: UInt16, tls: Bool)? {
        let text = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let hasScheme = text.contains("://")
        guard let parts = URLComponents(string: hasScheme ? text : "mqtt://" + text),
              let name = parts.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !name.isEmpty
        else { return nil }
        switch parts.scheme?.lowercased() {
        // A web address' port is the web page's, not the broker's.
        case "http", "https": return (name, 1883, false)
        case "mqtts":
            return UInt16(exactly: parts.port ?? 8883).flatMap { $0 > 0 ? (name, $0, true) : nil }
        case "mqtt":
            return UInt16(exactly: parts.port ?? 1883).flatMap { $0 > 0 ? (name, $0, !hasScheme && $0 == 8883) : nil }
        // Such as ws://, which is not spoken here.
        default: return nil
        }
    }
}

extension HomeAssistantAccount {
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        host = try values.decodeIfPresent(String.self, forKey: .host) ?? ""
        username = try values.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try values.decodeIfPresent(String.self, forKey: .password) ?? ""
        node = try values.decodeIfPresent(String.self, forKey: .node) ?? node
        announced = try values.decodeIfPresent(Set<String>.self, forKey: .announced) ?? []
    }
}

/// Kept like the Protect key: in a file only this user can read.
enum HomeAssistantAccountFile {
    private static let url = AppFolder.url.appendingPathComponent("homeassistant.json")

    static func read() -> HomeAssistantAccount {
        guard let data = try? Data(contentsOf: url),
              let account = try? JSONDecoder().decode(HomeAssistantAccount.self, from: data) else { return HomeAssistantAccount() }
        return account
    }

    static func write(_ account: HomeAssistantAccount) {
        guard let data = try? JSONEncoder().encode(account) else { return }
        PrivateFile.write(data, to: url)
    }
}

/// What Home Assistant is told about a window. Never its addresses.
struct HomeAssistantWindow: Equatable {
    var id: UUID
    var name: String
    /// Not hidden by choice; a window put away for now still counts as shown.
    var shown = true
    /// On the screen now, so it can be enlarged or connect again.
    var visible = true
    var enlarged = false
    var playing = false
    var canPlay = false
    var muted = true
    var hasSound = false
    /// 0 to 100.
    var volume = 50

    fileprivate var state: [String: Any] {
        func onOff(_ value: Bool) -> String { value ? "ON" : "OFF" }
        return [
            "show": onOff(shown), "play": onOff(playing), "mute": onOff(muted), "zoom": onOff(enlarged), "volume": volume,
            "visible": visible, "can_play": canPlay, "has_sound": hasSound,
        ]
    }
}

/// What Home Assistant can ask of a window.
enum HomeAssistantControl: String, CaseIterable {
    case show, play, mute, volume, zoom, reconnect

    /// Home Assistant's kind of entity.
    fileprivate var component: String {
        switch self {
        case .show, .play, .mute, .zoom: "switch"
        case .volume: "number"
        case .reconnect: "button"
        }
    }

    fileprivate var icon: String {
        switch self {
        case .show: "mdi:eye"
        case .play: "mdi:play-pause"
        case .mute: "mdi:volume-off"
        case .volume: "mdi:volume-high"
        case .zoom: "mdi:magnify-plus"
        case .reconnect: "mdi:refresh"
        }
    }

    fileprivate func title(_ window: String) -> String {
        switch self {
        case .show: L("%@ 顯示##ha", window)
        case .play: L("%@ 播放##ha", window)
        case .mute: L("%@ 靜音##ha", window)
        case .volume: L("%@ 音量##ha", window)
        case .zoom: L("%@ 放大##ha", window)
        case .reconnect: L("%@ 重新連線##ha", window)
        }
    }

    /// The part of the window's state that says whether this can be used now; nil is always.
    fileprivate var needs: String? {
        switch self {
        case .show: nil
        case .play: "can_play"
        case .mute, .volume: "has_sound"
        case .zoom, .reconnect: "visible"
        }
    }
}

struct HomeAssistantCommand: Equatable {
    enum Value: Equatable {
        case on(Bool)
        case volume(Double)
        case press
    }

    var window: UUID
    var control: HomeAssistantControl
    var value: Value
}

/// The topics and what is written in them.
struct HomeAssistantTopics {
    var node: String

    var status: String { "porthole/\(node)/status" }
    var commands: String { "porthole/\(node)/+/set/+" }
    /// Where Home Assistant says it has started.
    static let birth = "homeassistant/status"

    func state(_ window: UUID) -> String { "porthole/\(node)/\(window.uuidString.lowercased())/state" }

    /// What makes Home Assistant add a window's entities, by topic.
    func discovery(_ window: HomeAssistantWindow, version: String) -> [String: String] {
        let id = window.id.uuidString.lowercased()
        var result: [String: String] = [:]
        for control in HomeAssistantControl.allCases {
            var available: [[String: String]] = [["topic": status]]
            if let needs = control.needs {
                available.append(["topic": state(window.id),
                                  "value_template": "{{ 'online' if value_json.\(needs) else 'offline' }}"])
            }
            var config: [String: Any] = [
                "name": control.title(window.name),
                "unique_id": "\(node)_\(id)_\(control.rawValue)",
                "icon": control.icon,
                "command_topic": "porthole/\(node)/\(id)/set/\(control.rawValue)",
                "availability": available,
                "availability_mode": "all",
                "device": ["identifiers": [node], "name": "Porthole", "manufacturer": "Porthole", "sw_version": version],
                "origin": ["name": "Porthole", "sw_version": version, "support_url": "https://github.com/othree/porthole"],
            ]
            if control.component != "button" {
                config["state_topic"] = state(window.id)
                config["value_template"] = "{{ value_json.\(control.rawValue) }}"
            }
            if control == .volume {
                config["min"] = 0
                config["max"] = 100
                config["unit_of_measurement"] = "%"
                config["mode"] = "slider"
            }
            result["homeassistant/\(control.component)/\(node)/\(id)_\(control.rawValue)/config"] = Self.json(config)
        }
        return result
    }

    func stateText(_ window: HomeAssistantWindow) -> String { Self.json(window.state) }

    /// Reads a command; nil when it is for something else or makes no sense.
    func command(_ message: MQTTMessage) -> HomeAssistantCommand? {
        // A kept message is an old command, played back on every connection.
        guard !message.retain else { return nil }
        let parts = message.topic.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == "porthole", parts[1] == node, parts[3] == "set",
              let window = UUID(uuidString: parts[2]), let control = HomeAssistantControl(rawValue: parts[4])
        else { return nil }
        let value: HomeAssistantCommand.Value
        switch control.component {
        case "switch":
            guard ["ON", "OFF"].contains(message.text) else { return nil }
            value = .on(message.text == "ON")
        case "number":
            guard let percent = Double(message.text), (0...100).contains(percent) else { return nil }
            value = .volume(percent / 100)
        default:
            value = .press
        }
        return HomeAssistantCommand(window: window, control: control, value: value)
    }

    /// Sorted, so the same content is always the same text.
    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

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
