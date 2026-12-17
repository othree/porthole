import CoreMedia
import Foundation

public struct VideoInfo: Equatable, Sendable {
    public var codec: VideoCodec
    public var width: Int
    public var height: Int
}

/// Turns frames of NAL units into `CMSampleBuffer`s that the system decoder accepts.
final class SampleBufferBuilder {
    let codec: VideoCodec
    private var vps: [UInt8]?
    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var format: CMVideoFormatDescription?
    private var waitingForKeyframe = true
    private var lastTimestamp: UInt32?
    private var elapsedTicks: Int64 = 0

    init(codec: VideoCodec) {
        self.codec = codec
    }

    var videoInfo: VideoInfo? {
        guard let format else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        return VideoInfo(codec: codec, width: Int(size.width), height: Int(size.height))
    }

    /// Drops frames until the next keyframe. Call after the decoder was flushed.
    func requireKeyframe() {
        waitingForKeyframe = true
    }

    /// Stores a parameter set (SPS, PPS or VPS). Other NAL units are ignored.
    func absorbParameterSet(_ unit: [UInt8]) {
        switch kind(of: unit) {
        case .vps: if vps != unit { vps = unit; format = nil }
        case .sps: if sps != unit { sps = unit; format = nil }
        case .pps: if pps != unit { pps = unit; format = nil }
        default: break
        }
    }

    func makeSampleBuffer(_ unit: AccessUnit) -> CMSampleBuffer? {
        var slices: [[UInt8]] = []
        var isKeyframe = false
        for nal in unit.nalUnits {
            switch kind(of: nal) {
            case .vps, .sps, .pps:
                absorbParameterSet(nal)
            case .keyframeSlice:
                isKeyframe = true
                slices.append(nal)
            case .slice:
                slices.append(nal)
            case .other:
                break
            }
        }
        guard !slices.isEmpty else { return nil }

        if waitingForKeyframe {
            guard isKeyframe else { return nil }
            waitingForKeyframe = false
        }
        if format == nil {
            format = makeFormat()
        }
        guard let format else {
            waitingForKeyframe = true
            return nil
        }

        // The decoder expects each NAL unit prefixed with its length in 4 bytes.
        // Write directly into the block buffer to avoid an intermediate array allocation and copy.
        let totalLength = slices.reduce(0) { $0 + $1.count + 4 }
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: totalLength,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: totalLength, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        ) == noErr, let blockBuffer else { return nil }
        var dataPointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
            blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &dataPointer
        ) == noErr, let rawPointer = dataPointer else { return nil }
        var cursor = UnsafeMutableRawPointer(rawPointer)
        for nal in slices {
            let length = UInt32(nal.count)
            cursor.storeBytes(of: length.bigEndian, as: UInt32.self)
            cursor += 4
            if !nal.isEmpty {
                nal.withUnsafeBytes { bytes in
                    if let base = bytes.baseAddress {
                        cursor.copyMemory(from: base, byteCount: bytes.count)
                    }
                }
                cursor += nal.count
            }
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: presentationTime(for: unit.timestamp),
            decodeTimeStamp: .invalid
        )
        var size = totalLength
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }

        // Live view: show each frame as soon as it is decoded instead of waiting for its timestamp.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !isKeyframe {
                CFDictionarySetValue(
                    dictionary,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }
        return sampleBuffer
    }

    private func makeFormat() -> CMVideoFormatDescription? {
        switch codec {
        case .h264:
            guard let sps, let pps else { return nil }
            return try? CMVideoFormatDescription(
                h264ParameterSets: [Data(sps), Data(pps)], nalUnitHeaderLength: 4
            )
        case .h265:
            guard let vps, let sps, let pps else { return nil }
            return try? CMVideoFormatDescription(
                hevcParameterSets: [Data(vps), Data(sps), Data(pps)], nalUnitHeaderLength: 4
            )
        }
    }

    /// RTP video timestamps tick at 90 kHz and wrap around every 13 hours.
    private func presentationTime(for timestamp: UInt32) -> CMTime {
        if let lastTimestamp {
            elapsedTicks += Int64(Int32(bitPattern: timestamp &- lastTimestamp))
        }
        lastTimestamp = timestamp
        return CMTime(value: elapsedTicks, timescale: 90_000)
    }

    private enum NALKind { case vps, sps, pps, keyframeSlice, slice, other }

    private func kind(of unit: [UInt8]) -> NALKind {
        guard let first = unit.first else { return .other }
        switch codec {
        case .h264:
            switch first & 0x1f {
            case 7: return .sps
            case 8: return .pps
            case 5: return .keyframeSlice
            case 1...4: return .slice
            default: return .other
            }
        case .h265:
            switch (first >> 1) & 0x3f {
            case 32: return .vps
            case 33: return .sps
            case 34: return .pps
            case 16...21: return .keyframeSlice
            case 0...9: return .slice
            default: return .other
            }
        }
    }
}
