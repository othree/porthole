import Foundation
import Testing
@testable import RTSPKit

// MARK: - SDP

private let h264SDP = """
v=0
o=- 0 0 IN IP4 127.0.0.1
s=Stream
a=control:*
m=audio 0 RTP/AVP 97
a=rtpmap:97 MPEG4-GENERIC/48000/2
a=control:trackID=1
m=video 0 RTP/AVP 96
a=rtpmap:96 H264/90000
a=fmtp:96 packetization-mode=1; sprop-parameter-sets=Z0IAH6tAUB7TcBAQFA==,aM4yyA==; profile-level-id=42001F
a=control:trackID=0
"""

@Test func parsesH264Track() {
    let sdp = SDPDescription(h264SDP)
    #expect(sdp.sessionControl == "*")
    #expect(sdp.video?.codec == .h264)
    #expect(sdp.video?.payloadType == 96)
    #expect(sdp.video?.control == "trackID=0")
    #expect(sdp.video?.parameterSets.count == 2)
    #expect(sdp.video?.parameterSets.first?.first == 0x67)
    #expect(sdp.audioFormats == ["MPEG4-GENERIC/48000/2"])
}

@Test func parsesH265Track() {
    let sdp = SDPDescription("""
    v=0
    m=video 0 RTP/AVP 98
    a=rtpmap:98 H265/90000
    a=fmtp:98 sprop-vps=QAEMAf//AWAAAAMAAAMAAAMAAAMAlqwJ; sprop-sps=QgEBAWAAAAMAAAMAAAMAAAMAlqADwIAQ5Y2uSTK8BA; sprop-pps=RAHAcvBTJA==
    a=control:streamid=0
    """)
    #expect(sdp.video?.codec == .h265)
    #expect(sdp.video?.parameterSets.count == 3)
    // The SPS in this line has no base64 padding and must still decode.
    #expect(sdp.video?.parameterSets.map { ($0[0] >> 1) & 0x3f } == [32, 33, 34])
}

@Test func reportsMissingVideo() {
    #expect(SDPDescription("v=0\nm=audio 0 RTP/AVP 0\n").video == nil)
    #expect(throws: RTSPError.noVideoTrack) { try RTPVideoPipeline(sdp: "v=0\n") }
}

// MARK: - Stream parser

@Test func splitsResponsesAndInterleavedPackets() throws {
    var parser = RTSPStreamParser()
    var bytes = Data("RTSP/1.0 200 OK\r\nCSeq: 2\r\nContent-Length: 5\r\n\r\nhello".utf8)
    bytes.append(contentsOf: [0x24, 0, 0, 3, 1, 2, 3])
    bytes.append(Data("RTSP/1.0 404 Not Found\r\nCSeq: 3\r\n\r\n".utf8))

    // Feed one byte at a time: messages must only appear once complete.
    var messages: [RTSPInbound] = []
    for byte in bytes {
        parser.append(Data([byte]))
        while let message = try parser.next() {
            messages.append(message)
        }
    }
    #expect(messages.count == 3)
    guard case .response(let first) = messages[0],
          case .interleaved(let channel, let payload) = messages[1],
          case .response(let second) = messages[2]
    else {
        Issue.record("unexpected message order")
        return
    }
    #expect(first.statusCode == 200)
    #expect(first.cseq == 2)
    #expect(first.body == Array("hello".utf8))
    #expect(channel == 0)
    #expect(payload == [1, 2, 3])
    #expect(second.statusCode == 404)
    #expect(second.reason == "Not Found")
}

@Test func rejectsGarbage() {
    var parser = RTSPStreamParser()
    parser.append(Data(repeating: 0x41, count: 70_000))
    #expect(throws: RTSPParseError.self) { try parser.next() }
}

// MARK: - Depacketizer

private func rtp(_ payload: [UInt8], marker: Bool, timestamp: UInt32 = 1000, sequence: UInt16 = 1) -> RTPPacket {
    let header: [UInt8] = [
        0x80, (marker ? 0x80 : 0) | 96,
        UInt8(sequence >> 8), UInt8(sequence & 0xff),
        UInt8(timestamp >> 24), UInt8((timestamp >> 16) & 0xff), UInt8((timestamp >> 8) & 0xff), UInt8(timestamp & 0xff),
        0, 0, 0, 1,
    ]
    return RTPPacket(header + payload)!
}

@Test func parsesRTPHeaderWithExtensionAndPadding() {
    // Version 2, padding, extension with one 4-byte word, then payload [9, 8] and 2 bytes of padding.
    let bytes: [UInt8] = [0xb0, 0xe0, 0, 7, 0, 0, 0, 5, 0, 0, 0, 1,
                          0xbe, 0xde, 0, 1, 0, 0, 0, 0,
                          9, 8, 0, 2]
    let packet = RTPPacket(bytes)
    #expect(packet?.marker == true)
    #expect(packet?.payloadType == 96)
    #expect(packet?.sequenceNumber == 7)
    #expect(packet?.timestamp == 5)
    #expect(packet.map { Array($0.payload) } == [9, 8])
    #expect(RTPPacket([0x80, 0x60]) == nil)
}

@Test func h264SingleAggregatedAndFragmentedUnits() {
    var depacketizer = Depacketizer(codec: .h264)
    // STAP-A carrying an SPS (2 bytes) and a PPS (2 bytes).
    #expect(depacketizer.push(rtp([24, 0, 2, 0x67, 0xaa, 0, 2, 0x68, 0xbb], marker: false)).isEmpty)
    // An IDR slice (type 5, NRI 3) split in three FU-A packets.
    #expect(depacketizer.push(rtp([0x7c, 0x85, 1, 2], marker: false)).isEmpty)
    #expect(depacketizer.push(rtp([0x7c, 0x05, 3], marker: false)).isEmpty)
    let frames = depacketizer.push(rtp([0x7c, 0x45, 4], marker: true))
    #expect(frames.count == 1)
    #expect(frames.first?.nalUnits == [[0x67, 0xaa], [0x68, 0xbb], [0x65, 1, 2, 3, 4]])

    // A single NAL unit frame.
    let next = depacketizer.push(rtp([0x41, 9], marker: true, timestamp: 4000))
    #expect(next.first?.nalUnits == [[0x41, 9]])
    #expect(next.first?.timestamp == 4000)
}

@Test func h264FrameEndsWhenTimestampChangesWithoutMarker() {
    var depacketizer = Depacketizer(codec: .h264)
    #expect(depacketizer.push(rtp([0x41, 1], marker: false, timestamp: 1000)).isEmpty)
    let frames = depacketizer.push(rtp([0x41, 2], marker: false, timestamp: 4000))
    #expect(frames.count == 1)
    #expect(frames.first?.timestamp == 1000)
    #expect(frames.first?.nalUnits == [[0x41, 1]])
}

@Test func h264IgnoresFragmentWithoutStart() {
    var depacketizer = Depacketizer(codec: .h264)
    #expect(depacketizer.push(rtp([0x7c, 0x45, 4], marker: true)).isEmpty)
}

@Test func h265AggregatedAndFragmentedUnits() {
    var depacketizer = Depacketizer(codec: .h265)
    // Aggregation packet (type 48) with a VPS (type 32) and an SPS (type 33).
    #expect(depacketizer.push(rtp([0x60, 0x01, 0, 3, 0x40, 0x01, 0xaa, 0, 3, 0x42, 0x01, 0xbb], marker: false)).isEmpty)
    // An IDR_W_RADL slice (type 19) split in two fragmentation units (type 49).
    #expect(depacketizer.push(rtp([0x62, 0x01, 0x80 | 19, 1, 2], marker: false)).isEmpty)
    let frames = depacketizer.push(rtp([0x62, 0x01, 0x40 | 19, 3], marker: true))
    #expect(frames.first?.nalUnits == [[0x40, 0x01, 0xaa], [0x42, 0x01, 0xbb], [0x26, 0x01, 1, 2, 3]])
}

// MARK: - Client helpers

@Test func resolvesControlURLs() {
    let base = "rtsp://192.168.0.1:7447/alias"
    #expect(RTSPClient.resolve("trackID=0", against: base) == "rtsp://192.168.0.1:7447/alias/trackID=0")
    #expect(RTSPClient.resolve("trackID=0", against: base + "/") == "rtsp://192.168.0.1:7447/alias/trackID=0")
    #expect(RTSPClient.resolve("rtsp://other/track", against: base) == "rtsp://other/track")
    #expect(RTSPClient.resolve("*", against: base) == base)
    #expect(RTSPClient.resolve(nil, against: base) == base)
}

@Test func rejectsNonRTSPURLs() {
    #expect(throws: RTSPError.invalidURL) { try RTSPClient(url: URL(string: "http://192.168.0.1/")!) }
    #expect(throws: RTSPError.invalidURL) { try RTSPClient(url: URL(string: "rtsps://192.168.0.1:7441/a")!) }
}

@Test func buildsDigestAuthorization() {
    // Example from RFC 2617 section 3.5, without qop.
    let challenge = #"Digest realm="testrealm@host.com", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41""#
    let authenticator = RTSPAuthenticator(username: "Mufasa", password: "Circle Of Life", challenge: challenge)
    let header = authenticator?.header(method: "GET", uri: "/dir/index.html", requestCount: 1)
    #expect(header?.contains(#"response="670fd8c2df070c60b045671b8b24ff02""#) == true)
    #expect(header?.contains(#"opaque="5ccc069c403ebaf9f0171e9517f40e41""#) == true)
}

@Test func buildsBasicAuthorization() {
    let authenticator = RTSPAuthenticator(username: "user", password: "pass", challenge: #"Basic realm="cam""#)
    #expect(authenticator?.header(method: "DESCRIBE", uri: "rtsp://x/", requestCount: 1) == "Basic dXNlcjpwYXNz")
}
