import Foundation
import Network

/// One connection to an MQTT broker. Everything happens on the main queue. It does not
/// connect again by itself: when it ends, make another.
public final class MQTTClient {
    public enum Failure: Error, Equatable {
        /// The broker turned down the user name or password.
        case refused
        /// The broker turned the connection down for another reason, by its code.
        case rejected(UInt8)
        /// The user may not subscribe to the topics.
        case notAllowed
        /// Nothing answered in time.
        case timedOut
        /// What answered does not speak MQTT.
        case notMQTT
        case closed
        case network(String)
    }

    /// The broker accepted the connection.
    public var onConnect: (() -> Void)?
    public var onMessage: ((MQTTMessage) -> Void)?
    /// The connection ended without being asked to. Called once.
    public var onEnd: ((Failure) -> Void)?

    private let connection: NWConnection
    private let hello: Data
    private let keepAlive: TimeInterval
    private var parser = MQTTParser()
    private var timer: Timer?
    private var lastHeard = ProcessInfo.processInfo.systemUptime
    private var accepted = false
    private var ended = false
    private var packetID: UInt16 = 0

    /// With `tls` the broker's certificate must be one this Mac trusts, and match its name.
    public init(host: String, port: UInt16, tls: Bool = false, clientID: String, username: String, password: String,
                keepAlive: UInt16 = 30, will: MQTTMessage? = nil) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 1883, using: tls ? .tls : .tcp)
        hello = MQTTPacket.connect(clientID: clientID, username: username, password: password, keepAlive: keepAlive, will: will)
        self.keepAlive = TimeInterval(keepAlive)
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.ended else { return }
            switch state {
            case .ready:
                self.send(self.hello)
                self.receive()
            // Waiting means it did not work now; trying again is up to the owner.
            case .waiting(let error), .failed(let error):
                self.end(.network(error.localizedDescription))
            default:
                break
            }
        }
        connection.start(queue: .main)
        schedule(after: 10) { [weak self] in self?.end(.timedOut) }
    }

    public func subscribe(_ topics: [String]) {
        // 0 is not a packet number.
        packetID = packetID == .max ? 1 : packetID + 1
        send(MQTTPacket.subscribe(id: packetID, topics: topics))
    }

    public func publish(_ message: MQTTMessage) {
        guard accepted else { return }
        send(MQTTPacket.publish(message))
    }

    /// Says goodbye, so the broker does not send the will, and closes once everything is sent.
    public func disconnect(completion: (() -> Void)? = nil) {
        guard !ended, accepted else {
            stop()
            completion?()
            return
        }
        ended = true
        timer?.invalidate()
        let connection = connection
        connection.send(content: MQTTPacket.disconnect, contentContext: .finalMessage, completion: .contentProcessed { _ in
            connection.cancel()
            completion?()
        })
        // A network that takes nothing any more does not keep the connection around.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
    }

    private func stop() {
        ended = true
        timer?.invalidate()
        connection.cancel()
    }

    private func end(_ failure: Failure) {
        guard !ended else { return }
        stop()
        onEnd?(failure)
    }

    private func send(_ data: Data) {
        guard !ended else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error { self?.end(.network(error.localizedDescription)) }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, !self.ended else { return }
            if let data {
                self.lastHeard = ProcessInfo.processInfo.systemUptime
                self.parser.append(data)
                do {
                    while !self.ended, let packet = try self.parser.next() { self.handle(packet) }
                } catch {
                    return self.end(.notMQTT)
                }
            }
            if let error { return self.end(.network(error.localizedDescription)) }
            if done { return self.end(.closed) }
            self.receive()
        }
    }

    private func handle(_ packet: MQTTIncoming) {
        // The first thing a broker says is whether it accepts the connection.
        guard accepted else {
            guard case .connected(let code) = packet else { return end(.notMQTT) }
            switch code {
            case 0: break
            case 4, 5: return end(.refused)
            default: return end(.rejected(code))
            }
            accepted = true
            schedule(after: keepAlive, repeats: true) { [weak self] in self?.keepUp() }
            onConnect?()
            return
        }
        switch packet {
        case .message(let message): onMessage?(message)
        case .subscribed(accepted: false): end(.notAllowed)
        default: break
        }
    }

    /// Pings, which the broker answers; a broker not heard from since the last two is gone.
    private func keepUp() {
        if ProcessInfo.processInfo.systemUptime - lastHeard > keepAlive * 2.5 { return end(.timedOut) }
        send(MQTTPacket.ping)
    }

    private func schedule(after seconds: TimeInterval, repeats: Bool = false, _ action: @escaping () -> Void) {
        timer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: repeats) { _ in action() }
        timer.tolerance = seconds / 10
        // Also while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
