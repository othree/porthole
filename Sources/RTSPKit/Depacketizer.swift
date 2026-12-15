import Foundation

struct RTPPacket {
    var payloadType: Int
    var marker: Bool
    var sequenceNumber: UInt16
    var timestamp: UInt32
    var payload: ArraySlice<UInt8>

    init?(_ bytes: [UInt8]) {
        guard bytes.count >= 12, bytes[0] >> 6 == 2 else { return nil }
        let csrcCount = Int(bytes[0] & 0x0f)
        let hasExtension = bytes[0] & 0x10 != 0
        let hasPadding = bytes[0] & 0x20 != 0
        marker = bytes[1] & 0x80 != 0
        payloadType = Int(bytes[1] & 0x7f)
        sequenceNumber = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        timestamp = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8 | UInt32(bytes[7])

        var start = 12 + csrcCount * 4
        if hasExtension {
            guard bytes.count >= start + 4 else { return nil }
            let words = Int(bytes[start + 2]) << 8 | Int(bytes[start + 3])
            start += 4 + words * 4
        }
        var end = bytes.count
        if hasPadding, let padding = bytes.last {
            end -= Int(padding)
        }
        guard start <= end else { return nil }
        payload = bytes[start..<end]
    }
}

/// The NAL units of one video frame, without start codes or length prefixes.
struct AccessUnit {
    var timestamp: UInt32
    var nalUnits: [[UInt8]]
}

/// Rebuilds NAL units from RTP payloads (RFC 6184 for H.264, RFC 7798 for H.265)
/// and groups them into frames.
struct Depacketizer {
    let codec: VideoCodec
    private var pending: [[UInt8]] = []
    private var pendingTimestamp: UInt32?
    private var fragment: [UInt8]?

    init(codec: VideoCodec) {
        self.codec = codec
    }

    mutating func reset() {
        pending = []
        pendingTimestamp = nil
        fragment = nil
    }

    /// Returns the frames completed by this packet: usually none or one.
    mutating func push(_ packet: RTPPacket) -> [AccessUnit] {
        var completed: [AccessUnit] = []

        // A new timestamp means the previous frame ended without a marker bit.
        if let timestamp = pendingTimestamp, timestamp != packet.timestamp, !pending.isEmpty {
            completed.append(AccessUnit(timestamp: timestamp, nalUnits: pending))
            pending = []
            fragment = nil
        }
        pendingTimestamp = packet.timestamp

        switch codec {
        case .h264: pushH264(packet.payload)
        case .h265: pushH265(packet.payload)
        }

        if packet.marker, !pending.isEmpty {
            completed.append(AccessUnit(timestamp: packet.timestamp, nalUnits: pending))
            pending = []
            pendingTimestamp = nil
        }
        return completed
    }

    private mutating func pushH264(_ payload: ArraySlice<UInt8>) {
        guard let first = payload.first else { return }
        let base = payload.startIndex
        switch first & 0x1f {
        case 1...23: // single NAL unit
            pending.append(Array(payload))
        case 24: // STAP-A: several NAL units, each with a 2-byte size
            appendAggregated(payload.dropFirst(1))
        case 28: // FU-A: one NAL unit split across packets
            guard payload.count >= 2 else { return }
            let header = payload[base + 1]
            let isStart = header & 0x80 != 0
            let isEnd = header & 0x40 != 0
            if isStart {
                fragment = [(first & 0xe0) | (header & 0x1f)]
            }
            guard fragment != nil else { return } // missed the start of this unit
            fragment?.append(contentsOf: payload.dropFirst(2))
            if isEnd, let unit = fragment {
                pending.append(unit)
                fragment = nil
            }
        default:
            break
        }
    }

    private mutating func pushH265(_ payload: ArraySlice<UInt8>) {
        guard payload.count >= 2 else { return }
        let base = payload.startIndex
        let first = payload[base]
        switch (first >> 1) & 0x3f {
        case 48: // aggregation packet
            appendAggregated(payload.dropFirst(2))
        case 49: // fragmentation unit
            guard payload.count >= 3 else { return }
            let header = payload[base + 2]
            let isStart = header & 0x80 != 0
            let isEnd = header & 0x40 != 0
            if isStart {
                fragment = [(first & 0x81) | ((header & 0x3f) << 1), payload[base + 1]]
            }
            guard fragment != nil else { return }
            fragment?.append(contentsOf: payload.dropFirst(3))
            if isEnd, let unit = fragment {
                pending.append(unit)
                fragment = nil
            }
        case 50: // PACI, not used by cameras
            break
        default:
            pending.append(Array(payload))
        }
    }

    private mutating func appendAggregated(_ units: ArraySlice<UInt8>) {
        var index = units.startIndex
        while index + 2 <= units.endIndex {
            let size = Int(units[index]) << 8 | Int(units[index + 1])
            index += 2
            guard size > 0, index + size <= units.endIndex else { return }
            pending.append(Array(units[index..<(index + size)]))
            index += size
        }
    }
}
