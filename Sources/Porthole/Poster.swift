import AppKit
import CoreImage

/// The still picture a paused window shows after the app is started again. One file per
/// paused window; a window that plays again, or is removed, has none.
enum Poster {
    private static let folder: URL = {
        let name = Bundle.main.bundleIdentifier == nil ? "Porthole-dev" : "Porthole"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name).appendingPathComponent("posters")
    }()

    private static func file(for id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).jpg")
    }

    static func save(_ pixelBuffer: CVPixelBuffer, for id: UUID) {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = CIContext().jpegRepresentation(of: image, colorSpace: space)
        else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(for: id), options: .atomic)
    }

    static func load(for id: UUID) -> CGImage? {
        guard let image = NSImage(contentsOf: file(for: id)) else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func remove(for id: UUID) {
        try? FileManager.default.removeItem(at: file(for: id))
    }

    /// Deletes every poster that does not belong to one of the given windows: leftovers of
    /// windows that were removed or are playing again.
    static func removeAll(except keep: Set<UUID>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for file in files {
            if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), keep.contains(id) { continue }
            try? FileManager.default.removeItem(at: file)
            removed += 1
        }
        if removed > 0 {
            log("清掉 \(removed) 個用不到的暫停畫面")
        }
    }
}
