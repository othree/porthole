import AppKit
import CoreImage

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

    /// Keeps the picture for the next launch and returns it for showing now.
    @discardableResult
    static func save(_ pixelBuffer: CVPixelBuffer, for id: UUID) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let picture = context.createCGImage(image, from: image.extent) else { return nil }
        let file = file(for: id)
        queue.async {
            guard let data = NSBitmapImageRep(cgImage: picture)
                .representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return picture
    }

    static func load(for id: UUID) -> CGImage? {
        // After any write still on its way.
        queue.sync {
            guard let image = NSImage(contentsOf: file(for: id)) else { return nil }
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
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
                log("刪除了 \(removed) 張用不到的暫停畫面")
            }
        }
    }
}
