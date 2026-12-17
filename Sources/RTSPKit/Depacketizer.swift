import Foundation

struct RTPPacket {
    var payloadType: Int
    var marker: Bool
    var sequenceNumber: UInt16
    var timestamp: UInt32
    var payload: ArraySlice<UInt8>

    init?(_ bytes: [UInt8]) {
        self.init(bytes[...])
    }

    init?(_ bytes: ArraySlice<UInt8>) {
        guard bytes.count >= 12 else { return nil }
        let base = bytes.startIndex
        guard bytes[base] >> 6 == 2 else { return nil }
        let csrcCount = Int(bytes[base] & 0x0f)
        let hasExtension = bytes[base] & 0x10 != 0
        let hasPadding = bytes[base] & 0x20 != 0
        marker = bytes[base + 1] & 0x80 != 0
        payloadType = Int(bytes[base + 1] & 0x7f)
        sequenceNumber = UInt16(bytes[base + 2]) << 8 | UInt16(bytes[base + 3])
        timestamp = UInt32(bytes[base + 4]) << 24 | UInt32(bytes[base + 5]) << 16 | UInt32(bytes[base + 6]) << 8 | UInt32(bytes[base + 7])

        var start = 12 + csrcCount * 4
        if hasExtension {
            guard bytes.count >= start + 4 else { return nil }
            let words = Int(bytes[base + start + 2]) << 8 | Int(bytes[base + start + 3])
            start += 4 + words * 4
        }
        var end = bytes.count
        if hasPadding, let padding = bytes.last {
            end -= Int(padding)
        }
        guard start <= end else { return nil }
        payload = bytes[(base + start)..<(base + end)]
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
    private var pendingBytes = 0
    private var pendingTimestamp: UInt32?
    private var fragment: [UInt8]?
    private var lastSequence: UInt16?
    /// The frame a lost packet belonged to, or may have: it is incomplete and is not handed on.
    private var damagedTimestamp: UInt32?
    private var lost = false

    /// Whether a packet went missing since the last call. What follows a lost packet cannot
    /// be decoded properly until the next keyframe.
    mutating func takeLoss() -> Bool {
        defer { lost = false }
        return lost
    }

    /// Larger than any real frame, even 4K intra.
    static let frameLimit = 16_000_000

    init(codec: VideoCodec) {
        self.codec = codec
    }

    mutating func reset() {
        pending = []
        pendingBytes = 0
        pendingTimestamp = nil
        fragment = nil
        lastSequence = nil
        damagedTimestamp = nil
    }

    /// Returns the frames completed by this packet: usually none or one.
    mutating func push(_ packet: RTPPacket) -> [AccessUnit] {
        var completed: [AccessUnit] = []

        // Even over TCP a camera drops packets when its send buffer is full. A gap in the
        // numbering means the frame being put together has a hole in it.
        if let last = lastSequence, packet.sequenceNumber != last &+ 1 {
            pending = []
            pendingBytes = 0
            pendingTimestamp = nil
            fragment = nil
            damagedTimestamp = packet.timestamp
            lost = true
        }
        lastSequence = packet.sequenceNumber

        // A new timestamp means the previous frame ended without a marker bit.
        if let timestamp = pendingTimestamp, timestamp != packet.timestamp, !pending.isEmpty {
            completed.append(AccessUnit(timestamp: timestamp, nalUnits: pending))
            pending = []
            pendingBytes = 0
            fragment = nil
        }
        pendingTimestamp = packet.timestamp

        switch codec {
        case .h264: pushH264(packet.payload)
        case .h265: pushH265(packet.payload)
        }

        // A stream that never ends its frame would fill memory; drop it and wait for the next whole one.
        if pendingBytes + (fragment?.count ?? 0) > Self.frameLimit {
            pending = []
            pendingBytes = 0
            fragment = nil
            damagedTimestamp = packet.timestamp
            lost = true
        }

        if packet.marker, !pending.isEmpty {
            completed.append(AccessUnit(timestamp: packet.timestamp, nalUnits: pending))
            pending = []
            pendingBytes = 0
            pendingTimestamp = nil
        }
        if let damaged = damagedTimestamp {
            completed.removeAll { $0.timestamp == damaged }
            if packet.timestamp != damaged || packet.marker {
                damagedTimestamp = nil
            }
        }
        return completed
    }

    private mutating func appendUnit(_ unit: [UInt8]) {
        pendingBytes += unit.count
        pending.append(unit)
    }

    private mutating func pushH264(_ payload: ArraySlice<UInt8>) {
        guard let first = payload.first else { return }
        let base = payload.startIndex
        switch first & 0x1f {
        case 1...23: // single NAL unit
            appendUnit(Array(payload))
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
                appendUnit(unit)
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
                appendUnit(unit)
                fragment = nil
            }
        case 50: // PACI, not used by cameras
            break
        default:
            appendUnit(Array(payload))
        }
    }

    private mutating func appendAggregated(_ units: ArraySlice<UInt8>) {
        var index = units.startIndex
        while index + 2 <= units.endIndex {
            let size = Int(units[index]) << 8 | Int(units[index + 1])
            index += 2
            guard size > 0, index + size <= units.endIndex else { return }
            appendUnit(Array(units[index..<(index + size)]))
            index += size
        }
    }
}
