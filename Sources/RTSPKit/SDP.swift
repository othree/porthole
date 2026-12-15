import Foundation

public enum VideoCodec: String, Sendable {
    case h264 = "H.264"
    case h265 = "H.265"
}

struct SDPVideoTrack: Equatable {
    var payloadType: Int
    var codec: VideoCodec
    var control: String?
    /// Parameter sets found in the `fmtp` line (SPS/PPS, plus VPS for H.265), without start codes.
    var parameterSets: [[UInt8]]
}

/// The parts of an SDP description needed to play one video track.
struct SDPDescription: Equatable {
    var sessionControl: String?
    var video: SDPVideoTrack?
    /// Names of the audio formats on offer, such as "MPEG4-GENERIC/48000/2". Audio is not played yet;
    /// this is reported so the log shows what a camera sends.
    var audioFormats: [String] = []

    init(_ text: String) {
        var seenMedia = false
        var inVideo = false
        var videoFound = false
        var payloadTypes: [Int] = []
        var codecs: [Int: VideoCodec] = [:]
        var fmtp: [Int: String] = [:]
        var control: String?
        var inAudio = false

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("m=") {
                seenMedia = true
                inAudio = line.hasPrefix("m=audio")
                // Only the first video section is used.
                if line.hasPrefix("m=video"), !videoFound {
                    videoFound = true
                    inVideo = true
                    payloadTypes = line.split(separator: " ").dropFirst(3).compactMap { Int($0) }
                } else {
                    inVideo = false
                }
            } else if line.hasPrefix("a=control:") {
                let value = String(line.dropFirst("a=control:".count))
                if !seenMedia {
                    sessionControl = value
                } else if inVideo {
                    control = value
                }
            } else if inAudio, line.hasPrefix("a=rtpmap:") {
                if let name = line.split(separator: " ", maxSplits: 1).last {
                    audioFormats.append(String(name))
                }
            } else if inVideo, line.hasPrefix("a=rtpmap:") {
                // a=rtpmap:96 H264/90000
                let parts = line.dropFirst("a=rtpmap:".count).split(separator: " ", maxSplits: 1)
                guard parts.count == 2, let type = Int(parts[0]) else { continue }
                let name = parts[1].split(separator: "/").first.map { $0.uppercased() } ?? ""
                switch name {
                case "H264": codecs[type] = .h264
                case "H265", "HEVC": codecs[type] = .h265
                default: break
                }
            } else if inVideo, line.hasPrefix("a=fmtp:") {
                // a=fmtp:96 packetization-mode=1; sprop-parameter-sets=Z0IA...,aM4...
                let parts = line.dropFirst("a=fmtp:".count).split(separator: " ", maxSplits: 1)
                guard parts.count == 2, let type = Int(parts[0]) else { continue }
                fmtp[type] = String(parts[1])
            }
        }

        guard let type = payloadTypes.first(where: { codecs[$0] != nil }), let codec = codecs[type] else {
            return
        }
        video = SDPVideoTrack(
            payloadType: type,
            codec: codec,
            control: control,
            parameterSets: Self.parameterSets(fromFmtp: fmtp[type] ?? "")
        )
    }

    static func parameterSets(fromFmtp fmtp: String) -> [[UInt8]] {
        var sets: [[UInt8]] = []
        for parameter in fmtp.split(separator: ";") {
            let pair = parameter.trimmingCharacters(in: .whitespaces)
            guard let equals = pair.firstIndex(of: "=") else { continue }
            let key = pair[..<equals].lowercased()
            let value = pair[pair.index(after: equals)...]
            guard ["sprop-parameter-sets", "sprop-vps", "sprop-sps", "sprop-pps"].contains(key) else {
                continue
            }
            for encoded in value.split(separator: ",") {
                if let data = Data(base64Encoded: padded(String(encoded))), !data.isEmpty {
                    sets.append([UInt8](data))
                }
            }
        }
        return sets
    }

    /// Some cameras drop the trailing `=` padding from base64.
    private static func padded(_ base64: String) -> String {
        let remainder = base64.count % 4
        return remainder == 0 ? base64 : base64 + String(repeating: "=", count: 4 - remainder)
    }
}
