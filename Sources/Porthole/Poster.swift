import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// The still picture a paused window shows after the app is started again. One file per
/// paused window; a window that plays again, or is removed, has none.
enum Poster {
    private static let folder = AppFolder.url.appendingPathComponent("posters")
    /// Making one is costly, and one serves every window.
    private static let context = CIContext()
    /// Files are written and removed here, in the order asked for, off the main thread.
    private static let queue = DispatchQueue(label: "porthole.poster", qos: .utility)

    private static func file(for id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString + ".jpg")
    }

    /// Keeps the picture for the next launch and hands the decoded image back on the main thread.
    static func save(_ pixelBuffer: CVPixelBuffer, for id: UUID, completion: @escaping (CGImage?) -> Void = { _ in }) {
        let file = file(for: id)
        queue.async {
            let image = CIImage(cvPixelBuffer: pixelBuffer)
            let picture = context.createCGImage(image, from: image.extent)
            DispatchQueue.main.async { completion(picture) }
            guard let picture else { return }
            // ImageIO throughout: unlike AppKit's image classes it is at home on any thread.
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, picture, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return }
            PrivateFile.write(data as Data, to: file)
        }
    }

    static func load(for id: UUID) -> CGImage? {
        // After any write still on its way.
        queue.sync {
            guard let source = CGImageSourceCreateWithURL(file(for: id) as CFURL, nil) else { return nil }
            // Decoded here and now: the file may be removed before the picture is first drawn.
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
    }

    /// Waits until everything asked for so far is on disk, before the app quits.
    static func finishWriting() {
        queue.sync {}
    }

    static func remove(for id: UUID) {
        let file = file(for: id)
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// Deletes every poster that does not belong to one of the given windows: leftovers of
    /// windows that were removed or are playing again.
    static func removeAll(except keep: Set<UUID>) {
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            var removed = 0
            for file in files {
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), keep.contains(id) { continue }
                try? FileManager.default.removeItem(at: file)
                removed += 1
            }
            if removed > 0 {
                log(L("刪除了 %@ 張用不到的暫停畫面", removed))
            }
        }
    }
}
