import AppKit
import StreamSource

/// Turns links and files that were dragged in into the text of a window's address field.
enum Dropped {
    struct Result: Equatable {
        /// The address text; empty when nothing could be used.
        var text: String
        /// A name for a new window, or nil to make one up.
        var name: String?
        /// What could not be shown, by file name or address.
        var refused: [String]
    }

    /// The file types of a list of addresses.
    static let listTypes: Set<String> = ["txt", "md", "markdown"]

    /// The links and files on a drag's pasteboard, in order. Lines of text that are addresses count too.
    static func urls(on pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
        if !objects.isEmpty { return objects }
        let text = pasteboard.string(forType: .string) ?? ""
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let address = line.trimmingCharacters(in: .whitespaces)
            return address.contains("://") ? URL(string: address) : nil
        }
    }

    /// The text for a new window holding what was dropped: one address alone, several as a list.
    static func newWindow(_ urls: [URL]) -> Result {
        var result = appending(urls, to: "")
        if urls.count == 1, let url = urls.first, url.isFileURL, !result.text.isEmpty {
            result.name = name(of: url)
        } else if urls.count > 1, urls.allSatisfy(\.isFileURL) {
            // Pictures from one folder are named after it.
            let folders = Set(urls.map { $0.standardizedFileURL.deletingLastPathComponent() })
            if folders.count == 1, let folder = folders.first { result.name = folder.lastPathComponent }
        }
        return result
    }

    /// The address text with what was dropped added on lines of its own after what is there.
    static func appending(_ urls: [URL], to existing: String) -> Result {
        var refused: [String] = []
        let kept = existing.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let keptLines = kept.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        // One address alone keeps its plain form; a folder or a list file can only stand alone.
        if keptLines.isEmpty, urls.count == 1, let url = urls.first {
            // Any other file alone would be read as a list of addresses.
            if url.isFileURL, !StreamSource.isImage(url), !StreamPlan.isFolder(url),
               !listTypes.contains(url.pathExtension.lowercased()) {
                return Result(text: "", name: nil, refused: [label(url)])
            }
            let text = address(url, inList: false)
            if StreamPlan.parse(text).isValid { return Result(text: text, name: nil, refused: []) }
            return Result(text: "", name: nil, refused: [label(url)])
        }
        // A folder or a list file already there cannot share the field with anything else.
        if keptLines.count == 1, case .file = StreamPlan.parse(keptLines[0].trimmingCharacters(in: .whitespaces)) {
            return Result(text: "", name: nil, refused: urls.map(label))
        }
        var lines: [String] = []
        for url in urls {
            if url.isFileURL, !StreamSource.isImage(url) {
                refused.append(label(url))
                continue
            }
            let line = [address(url, inList: true), url.isFileURL ? name(of: url) : nil].compactMap { $0 }.joined(separator: " ")
            if StreamPlan.lines(in: line + "\n" + line).contains(where: { $0.kind == .invalid }) {
                refused.append(label(url))
            } else {
                lines.append(line)
            }
        }
        guard !lines.isEmpty else { return Result(text: "", name: nil, refused: refused) }
        // A path written alone has no "://", which a line of a list needs.
        let before = keptLines.count == 1 ? [listForm(keptLines[0])] : kept
        let trimmed = Array(before.reversed().drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }.reversed())
        return Result(text: (trimmed + lines).joined(separator: "\n"), name: nil, refused: refused)
    }

    /// An address as it is written on a line. A file is written as its path, or as a file:// address
    /// in a list or when the path has a space, since a space starts a line's name.
    static func address(_ url: URL, inList: Bool) -> String {
        guard url.isFileURL else { return url.absoluteString }
        let file = url.standardizedFileURL
        if !inList, !file.path.contains(where: \.isWhitespace) {
            return (file.path as NSString).abbreviatingWithTildeInPath
        }
        return file.absoluteString
    }

    /// A line holding only a picture's path, written as a list line instead.
    private static func listForm(_ line: String) -> String {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard let url = StreamSource.imageFile(text), !text.contains("://") else { return line }
        return url.standardizedFileURL.absoluteString
    }

    private static func name(of url: URL) -> String {
        // A folder's name is all of it, dots included.
        StreamPlan.isFolder(url) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    }

    private static func label(_ url: URL) -> String {
        // Only the host of an address: the rest can grant access, and this ends up in the log.
        url.isFileURL ? url.lastPathComponent : url.host ?? url.scheme ?? ""
    }
}

/// Lets links and files be dropped on the menu bar icon. The icon's window passes a drop to its delegate.
final class StatusDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    private let onDrop: ([URL]) -> Bool

    init(onDrop: @escaping ([URL]) -> Bool) {
        self.onDrop = onDrop
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Dropped.urls(on: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDrop(Dropped.urls(on: sender.draggingPasteboard))
    }
}
