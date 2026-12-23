import Foundation
import Testing
@testable import MQTTKit

@Test func writesConnectWithWillAndLogin() {
    let data = MQTTPacket.connect(clientID: "p", username: "u", password: "s", keepAlive: 30,
                                  will: MQTTMessage(topic: "t", text: "off", retain: true))
    #expect(Array(data) == [0x10, 24, 0, 4, 77, 81, 84, 84, 4, 0xE6, 0, 30,
                            0, 1, 112, 0, 1, 116, 0, 3, 111, 102, 102, 0, 1, 117, 0, 1, 115].withLength())
}

@Test func leavesThePasswordOutWithoutAUser() {
    let data = Array(MQTTPacket.connect(clientID: "p", username: "", password: "s", keepAlive: 30, will: nil))
    #expect(data[9] == 0x02)
    #expect(data.count == 15)
}

@Test func writesSubscribe() {
    #expect(Array(MQTTPacket.subscribe(id: 1, topics: ["a", "b"])) == [0x82, 10, 0, 1, 0, 1, 97, 0, 0, 1, 98, 0])
}

@Test func readsBackAPublishLongerThanOneLengthByte() throws {
    let message = MQTTMessage(topic: "porthole/大門", payload: Data(repeating: 7, count: 300), retain: true)
    var parser = MQTTParser()
    // Byte by byte, as slowly as a network could bring it.
    let bytes = Array(MQTTPacket.publish(message))
    for byte in bytes.dropLast() {
        parser.append(Data([byte]))
        #expect(try parser.next() == nil)
    }
    parser.append(Data([bytes.last!]))
    #expect(try parser.next() == .message(message))
    #expect(try parser.next() == nil)
}

@Test func readsSeveralPacketsThatArriveTogether() throws {
    var parser = MQTTParser()
    parser.append(Data([0x20, 2, 0, 5, 0x90, 3, 0, 1, 0x80, 0xD0, 0]))
    #expect(try parser.next() == .connected(code: 5))
    #expect(try parser.next() == .subscribed(accepted: false))
    #expect(try parser.next() == .pong)
    #expect(try parser.next() == nil)
}

@Test func skipsThePacketNumberAboveQualityZero() throws {
    var parser = MQTTParser()
    parser.append(Data([0x32, 6, 0, 1, 97, 0, 9, 88]))
    #expect(try parser.next() == .message(MQTTMessage(topic: "a", text: "X")))
}

@Test func refusesWhatIsNotMQTT() {
    // A topic said to be longer than its packet.
    var short = MQTTParser()
    short.append(Data([0x30, 2, 0, 9]))
    #expect(throws: MQTTParseError.self) { try short.next() }
    // A length that never ends, and one too large to wait for.
    var endless = MQTTParser()
    endless.append(Data([0x30, 0xFF, 0xFF, 0xFF, 0xFF, 1]))
    #expect(throws: MQTTParseError.self) { try endless.next() }
    var huge = MQTTParser()
    huge.append(Data([0x30, 0xFF, 0xFF, 0xFF, 0x7F]))
    #expect(throws: MQTTParseError.self) { try huge.next() }
}

private extension [UInt8] {
    /// Fills in the packet's length, so the test need not count it.
    func withLength() -> [UInt8] {
        var copy = self
        copy[1] = UInt8(count - 2)
        return copy
    }
}
