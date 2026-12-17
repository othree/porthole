import CoreMedia
import Foundation

public enum RTSPError: Error, LocalizedError, Equatable {
    case invalidURL
    case noVideoTrack
    case connection(String)
    case server(method: String, status: Int, reason: String)
    case authenticationFailed
    case timeout
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: L("RTSP 網址格式不正確")
        case .noVideoTrack: L("串流裡沒有 H.264 或 H.265 影像")
        case .connection(let message): L("連線失敗：%@", message)
        case .server(let method, let status, let reason): L("攝影機拒絕 %@：%@ %@", method, status, reason)
        case .authenticationFailed: L("帳號或密碼錯誤")
        case .timeout: L("太久沒有收到影像")
        case .malformed(let message): L("串流資料有誤：%@", message)
        }
    }
}

/// Turns the RTP packets of one video track into decodable sample buffers.
/// Not thread-safe: use it from one queue.
public final class RTPVideoPipeline {
    public let codec: VideoCodec
    public let payloadType: Int
    private var depacketizer: Depacketizer
    private let builder: SampleBufferBuilder

    /// - Parameter sdp: the session description returned by `DESCRIBE`.
    public convenience init(sdp: String) throws {
        guard let track = SDPDescription(sdp).video else { throw RTSPError.noVideoTrack }
        self.init(track: track)
    }

    init(track: SDPVideoTrack) {
        codec = track.codec
        payloadType = track.payloadType
        depacketizer = Depacketizer(codec: track.codec)
        builder = SampleBufferBuilder(codec: track.codec)
        for set in track.parameterSets {
            builder.absorbParameterSet(set)
        }
    }

    /// Size and codec of the video, known once the first keyframe arrived.
    public var videoInfo: VideoInfo? { builder.videoInfo }

    /// Feeds one RTP packet. Returns the frames it completed, ready for the decoder.
    public func push(rtpPacket bytes: [UInt8]) -> [CMSampleBuffer] {
        push(rtpPacket: bytes[...])
    }

    /// Feeds one RTP packet slice without copying it out of the stream parser's buffer.
    func push(rtpPacket bytes: ArraySlice<UInt8>) -> [CMSampleBuffer] {
        guard let packet = RTPPacket(bytes), packet.payloadType == payloadType else { return [] }
        let units = depacketizer.push(packet)
        if depacketizer.takeLoss() {
            // Frames after a lost packet build on one that is missing: wait for a keyframe.
            builder.requireKeyframe()
        }
        return units.compactMap { builder.makeSampleBuffer($0) }
    }

    /// Drops frames until the next keyframe. Call after flushing the decoder.
    public func requireKeyframe() {
        depacketizer.reset()
        builder.requireKeyframe()
    }
}
