import Foundation

/// A message kept or sent by the broker.
public struct MQTTMessage: Equatable, Sendable {
    public var topic: String
    public var payload: Data
    /// Sending: the broker keeps it for whoever subscribes later. Receiving: it was kept, not sent just now.
    public var retain: Bool

    public init(topic: String, payload: Data, retain: Bool = false) {
        self.topic = topic
        self.payload = payload
        self.retain = retain
    }

    public init(topic: String, text: String, retain: Bool = false) {
        self.init(topic: topic, payload: Data(text.utf8), retain: retain)
    }

    public var text: String { String(decoding: payload, as: UTF8.self) }
}

/// The packets of MQTT 3.1.1 a client sends, all at quality of service 0.
enum MQTTPacket {
    static func connect(clientID: String, username: String, password: String, keepAlive: UInt16, will: MQTTMessage?) -> Data {
        var flags: UInt8 = 0x02 // Clean session.
        var payload = string(clientID)
        if let will {
            flags |= 0x04 | (will.retain ? 0x20 : 0)
            payload += string(will.topic) + field(will.payload)
        }
        // A password may only come with a user name.
        if !username.isEmpty {
            flags |= 0x80
            payload += string(username)
            if !password.isEmpty {
                flags |= 0x40
                payload += string(password)
            }
        }
        return packet(0x10, string("MQTT") + Data([4, flags]) + number(keepAlive) + payload)
    }

    static func publish(_ message: MQTTMessage) -> Data {
        packet(message.retain ? 0x31 : 0x30, string(message.topic) + message.payload)
    }

    static func subscribe(id: UInt16, topics: [String]) -> Data {
        packet(0x82, number(id) + topics.reduce(Data()) { $0 + string($1) + Data([0]) })
    }

    static let ping = Data([0xC0, 0])
    static let disconnect = Data([0xE0, 0])

    private static func packet(_ header: UInt8, _ body: Data) -> Data {
        var data = Data([header])
        var length = body.count
        repeat {
            let byte = UInt8(length % 128)
            length /= 128
            data.append(length > 0 ? byte | 0x80 : byte)
        } while length > 0
        return data + body
    }

    private static func number(_ value: UInt16) -> Data { Data([UInt8(value >> 8), UInt8(value & 0xFF)]) }

    /// Bytes with their length in front, which leaves room for 65535 of them.
    private static func field(_ data: Data) -> Data {
        let data = data.prefix(Int(UInt16.max))
        return number(UInt16(data.count)) + data
    }

    private static func string(_ text: String) -> Data { field(Data(text.utf8)) }
}

/// What a broker sends to a client.
enum MQTTIncoming: Equatable {
    /// The answer to connecting; 0 is welcome.
    case connected(code: UInt8)
    case message(MQTTMessage)
    /// The answer to subscribing; false when a topic was refused.
    case subscribed(accepted: Bool)
    case pong
    case other
}

enum MQTTParseError: Error { case malformed, tooLarge }

/// Cuts the bytes that arrive into packets.
struct MQTTParser {
    /// Commands are a few bytes. A length far beyond that is not a broker talking to us.
    static let largestPacket = 1 << 20
    private var buffer: [UInt8] = []

    mutating func append(_ data: Data) { buffer += data }

    /// The next whole packet, or nil until more bytes arrive.
    mutating func next() throws -> MQTTIncoming? {
        guard buffer.count >= 2 else { return nil }
        var length = 0
        var shift = 0
        var index = 1
        while true {
            guard index <= 4 else { throw MQTTParseError.malformed }
            guard index < buffer.count else { return nil }
            let byte = buffer[index]
            length |= Int(byte & 0x7F) << shift
            shift += 7
            index += 1
            if byte & 0x80 == 0 { break }
        }
        guard length <= Self.largestPacket else { throw MQTTParseError.tooLarge }
        guard buffer.count >= index + length else { return nil }
        let header = buffer[0]
        let body = Array(buffer[index..<(index + length)])
        buffer.removeFirst(index + length)
        return try Self.read(header, body)
    }

    private static func read(_ header: UInt8, _ body: [UInt8]) throws -> MQTTIncoming {
        switch header >> 4 {
        case 2:
            guard body.count >= 2 else { throw MQTTParseError.malformed }
            return .connected(code: body[1])
        case 3:
            guard body.count >= 2 else { throw MQTTParseError.malformed }
            let end = 2 + (Int(body[0]) << 8 | Int(body[1]))
            // Above quality 0, which was not asked for, a packet number follows the topic.
            let start = end + (header & 0x06 == 0 ? 0 : 2)
            guard body.count >= start, let topic = String(bytes: body[2..<end], encoding: .utf8) else {
                throw MQTTParseError.malformed
            }
            return .message(MQTTMessage(topic: topic, payload: Data(body[start...]), retain: header & 1 == 1))
        case 9:
            guard body.count >= 3 else { throw MQTTParseError.malformed }
            return .subscribed(accepted: !body[2...].contains(0x80))
        case 13:
            return .pong
        default:
            return .other
        }
    }
}
