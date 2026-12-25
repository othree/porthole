import CryptoKit
import Foundation
import StreamSource

// MARK: - Account

/// The UniFi console to ask, and the API key made on it.
struct ProtectAccount: Codable, Equatable {
    /// An address such as 192.168.1.1, with or without https:// and a port.
    var host = ""
    var apiKey = ""
    /// SHA-256 of the certificate the console showed the first time. The console signs its own,
    /// so nothing else vouches for it: a different one later may be someone in between.
    var certificate: String?

    init(host: String = "", apiKey: String = "") {
        self.host = host
        self.apiKey = apiKey
    }

    /// The same console and key; the certificate learned is not part of what the user set.
    static func == (a: Self, b: Self) -> Bool { a.host == b.host && a.apiKey == b.apiKey }

    var isSet: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Where the Protect integration API lives on the console.
    var baseURL: URL? {
        var text = host.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        // Always encrypted: the key goes with every request.
        if text.lowercased().hasPrefix("http://") { text = "https://" + text.dropFirst("http://".count) }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url.appendingPathComponent("proxy/protect/integration/v1")
    }

    /// The console's host name alone, to tell which server's certificate to accept.
    var serverName: String? { baseURL?.host }
}

/// Where the account is kept: like the stream addresses, a file only this user can read,
/// since the key opens every camera.
enum ProtectAccountFile {
    private static let url = AppFolder.url.appendingPathComponent("protect.json")

    static func read() -> ProtectAccount {
        guard let data = try? Data(contentsOf: url),
              let account = try? JSONDecoder().decode(ProtectAccount.self, from: data) else { return ProtectAccount() }
        return account
    }

    static func write(_ account: ProtectAccount) {
        guard let data = try? JSONEncoder().encode(account) else { return }
        PrivateFile.write(data, to: url)
    }
}

// MARK: - What the console sends

struct ProtectCamera: Decodable, Identifiable, Equatable {
    var id: String
    var name: String?
    var state: String?

    var title: String { name?.isEmpty == false ? name! : L("未命名攝影機") }
    var isConnected: Bool { state == nil || state == "CONNECTED" }
}

/// A camera's RTSPS addresses by quality; a quality not turned on is nil.
struct ProtectStreams: Decodable, Equatable {
    var high: String?
    var medium: String?
    var low: String?

    /// Best first, as the address field takes them.
    var addresses: [String] { [high, medium, low].compactMap { $0 } }

    var missing: [String] {
        [("high", high), ("medium", medium), ("low", low)].filter { $0.1 == nil }.map(\.0)
    }

    /// The part of each address that names the stream, the same at every console address.
    var tokens: [String] { addresses.compactMap(ProtectStreams.token) }

    /// The first part of an RTSP or RTSPS address's path: Protect's name for the stream.
    static func token(in address: String) -> String? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              scheme == "rtsp" || scheme == "rtsps" else { return nil }
        let token = url.path.split(separator: "/").first.map(String.init)
        return token?.isEmpty == false ? token : nil
    }
}

/// Things a window can be told about.
enum ProtectEventKind: String, Codable, CaseIterable {
    case ring, person, vehicle, animal, package, motion

    var title: String {
        switch self {
        case .ring: L("門鈴")
        case .person: L("人")
        case .vehicle: L("車")
        case .animal: L("動物")
        case .package: L("包裹")
        case .motion: L("移動")
        }
    }
}

struct ProtectEvent: Equatable {
    var id: String
    var camera: String
    var kinds: Set<ProtectEventKind>
    /// Nil while it is still going on.
    var end: Date?

    /// Reads one message of the events subscription. Nil for anything that is not about a camera.
    static func parse(_ data: Data) -> ProtectEvent? {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let change = message["type"] as? String, change == "add" || change == "update",
              let item = message["item"] as? [String: Any],
              let id = item["id"] as? String,
              let camera = item["device"] as? String,
              let type = item["type"] as? String else { return nil }
        var kinds: Set<ProtectEventKind> = []
        switch type {
        case "ring":
            kinds = [.ring]
        case "motion":
            kinds = [.motion]
        case "smartDetectZone", "smartDetectLine", "smartDetectLoiterZone":
            let types = item["smartDetectTypes"] as? [String] ?? []
            kinds = Set(types.compactMap(ProtectEventKind.init(rawValue:)).filter { $0 != .ring && $0 != .motion })
        default:
            return nil
        }
        guard !kinds.isEmpty else { return nil }
        let end = (item["end"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        return ProtectEvent(id: id, camera: camera, kinds: kinds, end: end)
    }
}

/// What a window does when its camera sees something.
struct ProtectReaction: Codable, Equatable {
    enum Action: String, Codable, CaseIterable {
        case zoom, flash
        var title: String { self == .zoom ? L("放大") : L("閃框") }
    }

    enum FlashColor: String, Codable, CaseIterable {
        case red, orange, yellow, green, blue, purple, white
        var title: String {
            switch self {
            case .red: L("紅")
            case .orange: L("橘")
            case .yellow: L("黃")
            case .green: L("綠")
            case .blue: L("藍")
            case .purple: L("紫")
            case .white: L("白")
            }
        }
    }

    var kinds: Set<ProtectEventKind> = [.ring, .person]
    var action = Action.zoom
    var seconds = 15
    var color = FlashColor.red

    init() {}

    // Decoded by hand, so settings saved before a field existed still load.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kinds = try values.decodeIfPresent(Set<ProtectEventKind>.self, forKey: .kinds) ?? kinds
        action = (try? values.decodeIfPresent(Action.self, forKey: .action)) ?? action
        seconds = try values.decodeIfPresent(Int.self, forKey: .seconds) ?? seconds
        color = (try? values.decodeIfPresent(FlashColor.self, forKey: .color)) ?? color
    }
}

enum ProtectError: LocalizedError {
    case notSet, badAddress, unauthorized, status(Int), unreadable

    var errorDescription: String? {
        switch self {
        case .notSet: L("還沒填 Protect 的主機和 API 金鑰")
        case .badAddress: L("主機位址看不懂")
        case .unauthorized: L("API 金鑰不對，或沒有 Protect 的權限")
        case .status(let code): L("主控台回應錯誤（%@）", code)
        case .unreadable: L("主控台的回應看不懂")
        }
    }
}
