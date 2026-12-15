import CoreMedia
import Foundation
import RTSPKit
import VideoToolbox

// Checks that a stream can be received and decoded, without opening a window.
//
//   rtsp-probe <rtsp-url> [seconds]
//   rtsp-probe --replay <file.sdp> <packets.bin>
//
// The replay file holds RTP packets, each prefixed with its length as 2 big-endian bytes.

setvbuf(stdout, nil, _IOLBF, 0)

/// Decodes sample buffers with the system decoder and counts the frames that come out.
final class DecodeCounter {
    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?
    private(set) var submitted = 0
    private(set) var decoded = 0
    private(set) var failed = 0
    private let lock = NSLock()

    func decode(_ buffer: CMSampleBuffer) {
        guard let description = CMSampleBufferGetFormatDescription(buffer) else { return }
        if session == nil || !CMFormatDescriptionEqual(description, otherFormatDescription: format) {
            if let session { VTDecompressionSessionInvalidate(session) }
            session = nil
            format = description
            VTDecompressionSessionCreate(
                allocator: nil, formatDescription: description, decoderSpecification: nil,
                imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session
            )
        }
        guard let session else {
            failed += 1
            return
        }
        submitted += 1
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: buffer, flags: [], infoFlagsOut: nil) {
            [self] status, _, image, _, _ in
            lock.lock()
            if status == noErr, image != nil { decoded += 1 } else { failed += 1 }
            lock.unlock()
        }
        if status != noErr {
            lock.lock()
            failed += 1
            lock.unlock()
        }
    }

    func finish() {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
    }
}

func replay(sdpPath: String, packetsPath: String) throws {
    let sdp = try String(contentsOfFile: sdpPath, encoding: .utf8)
    let packets = [UInt8](try Data(contentsOf: URL(fileURLWithPath: packetsPath)))
    let pipeline = try RTPVideoPipeline(sdp: sdp)
    let counter = DecodeCounter()
    var index = 0
    var packetCount = 0
    while index + 2 <= packets.count {
        let length = Int(packets[index]) << 8 | Int(packets[index + 1])
        index += 2
        guard index + length <= packets.count else { break }
        packetCount += 1
        for buffer in pipeline.push(rtpPacket: Array(packets[index..<(index + length)])) {
            counter.decode(buffer)
        }
        index += length
    }
    counter.finish()
    let info = pipeline.videoInfo.map { "\($0.codec.rawValue) \($0.width)x\($0.height)" } ?? "unknown format"
    print("packets \(packetCount), \(info), frames \(counter.submitted), decoded \(counter.decoded), failed \(counter.failed)")
    exit(counter.decoded > 0 && counter.failed == 0 ? 0 : 1)
}

func probe(urlText: String, seconds: TimeInterval) throws {
    guard let url = URL(string: urlText) else { throw RTSPError.invalidURL }
    let client = try RTSPClient(url: url)
    let counter = DecodeCounter()
    let started = Date()
    client.onState = { state in
        print(String(format: "[%5.2fs] %@", Date().timeIntervalSince(started), "\(state)"))
        if case .failed(let error) = state {
            print("error: \(error.localizedDescription)")
            exit(1)
        }
    }
    client.onVideoInfo = { info in
        print(String(format: "[%5.2fs] video %@ %dx%d", Date().timeIntervalSince(started),
                     info.codec.rawValue, info.width, info.height))
    }
    client.onSampleBuffer = { counter.decode($0) }
    client.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        client.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            counter.finish()
            let fps = Double(counter.decoded) / seconds
            print(String(format: "frames %d, decoded %d, failed %d, about %.1f fps",
                         counter.submitted, counter.decoded, counter.failed, fps))
            exit(counter.decoded > 0 ? 0 : 1)
        }
    }
    dispatchMain()
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    if arguments.count == 3, arguments[0] == "--replay" {
        try replay(sdpPath: arguments[1], packetsPath: arguments[2])
    } else if let first = arguments.first, arguments.count <= 2 {
        try probe(urlText: first, seconds: arguments.count == 2 ? TimeInterval(arguments[1]) ?? 5 : 5)
    } else {
        print("usage: rtsp-probe <rtsp-url> [seconds]\n       rtsp-probe --replay <file.sdp> <packets.bin>")
        exit(2)
    }
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
