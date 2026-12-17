import Foundation

struct RTSPResponse {
    var statusCode: Int
    var reason: String
    /// Header names are lowercased. A header sent more than once keeps its last value here;
    /// `all(_:)` gives every value.
    var headers: [String: String]
    /// The values of headers that came more than once, in order.
    var repeated: [String: [String]] = [:]
    var body: [UInt8]

    /// Every value of a header: a server may send several `WWW-Authenticate` lines, one per scheme.
    func all(_ name: String) -> [String] {
        repeated[name] ?? headers[name].map { [$0] } ?? []
    }

    var cseq: Int? { headers["cseq"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
}

enum RTSPInbound {
    case response(RTSPResponse)
    /// An RTP or RTCP packet carried inside the RTSP connection.
    case interleaved(channel: UInt8, payload: ArraySlice<UInt8>)
    /// A request sent by the server. The client ignores these.
    case serverRequest(String)
}

enum RTSPParseError: Error {
    case malformed(String)
}

/// Splits the bytes of an RTSP connection into responses and interleaved RTP packets.
struct RTSPStreamParser {
    private var buffer: [UInt8] = []
    private var offset = 0
    private static let maxHeaderLength = 64 * 1024

    mutating func append(_ data: Data) {
        if offset > 256 * 1024 || offset == buffer.count {
            buffer.removeFirst(offset)
            offset = 0
        }
        buffer.append(contentsOf: data)
    }

    /// The next complete message, or nil when more bytes are needed.
    mutating func next() throws -> RTSPInbound? {
        let available = buffer.count - offset
        guard available > 0 else { return nil }

        if buffer[offset] == 0x24 { // "$" starts an interleaved frame
            guard available >= 4 else { return nil }
            let length = Int(buffer[offset + 2]) << 8 | Int(buffer[offset + 3])
            guard available >= 4 + length else { return nil }
            let channel = buffer[offset + 1]
            let payload = buffer[(offset + 4)..<(offset + 4 + length)]
            offset += 4 + length
            return .interleaved(channel: channel, payload: payload)
        }

        guard let headerEnd = findHeaderEnd() else {
            if available > Self.maxHeaderLength {
                throw RTSPParseError.malformed(L("沒有收到完整的 RTSP 標頭"))
            }
            return nil
        }
        let headerText = String(decoding: buffer[offset..<headerEnd], as: UTF8.self)
        var lines = headerText.components(separatedBy: "\r\n")
        let startLine = lines.removeFirst()

        var headers: [String: String] = [:]
        var repeated: [String: [String]] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let earlier = headers[name] {
                repeated[name, default: [earlier]].append(value)
            }
            headers[name] = value
        }

        let bodyLength = headers["content-length"].flatMap { Int($0) } ?? 0
        guard bodyLength >= 0, bodyLength <= 1024 * 1024 else {
            throw RTSPParseError.malformed(L("Content-Length 不合理"))
        }
        let bodyStart = headerEnd + 4
        guard buffer.count - bodyStart >= bodyLength else { return nil }
        let body = Array(buffer[bodyStart..<(bodyStart + bodyLength)])
        offset = bodyStart + bodyLength

        guard startLine.hasPrefix("RTSP/") else {
            return .serverRequest(startLine)
        }
        // RTSP/1.0 200 OK
        let parts = startLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let code = Int(parts[1]) else {
            throw RTSPParseError.malformed(L("無法解析狀態列：%@", startLine))
        }
        return .response(RTSPResponse(
            statusCode: code,
            reason: parts.count > 2 ? String(parts[2]) : "",
            headers: headers,
            repeated: repeated,
            body: body
        ))
    }

    /// Index of the `\r\n\r\n` that ends the header block.
    private func findHeaderEnd() -> Int? {
        guard buffer.count - offset >= 4 else { return nil }
        var index = offset
        let last = buffer.count - 4
        while index <= last {
            if buffer[index] == 13, buffer[index + 1] == 10, buffer[index + 2] == 13, buffer[index + 3] == 10 {
                return index
            }
            index += 1
        }
        return nil
    }
}
