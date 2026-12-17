import AppKit

/// The log, kept in a file as well as in memory, so what happened before a crash can be read
/// afterwards. Two files of up to 1 MB: the current one, and the one before it.
enum LogFile {
    static let folder = AppFolder.url.appendingPathComponent("logs")
    static let current = folder.appendingPathComponent("porthole.log")
    static let previous = folder.appendingPathComponent("porthole.1.log")
    private static let maxSize: UInt64 = 1 << 20
    /// Lines are written here, in order, off the main thread: a main thread that hangs
    /// still gets its last words onto the disk.
    private static let queue = DispatchQueue(label: "porthole.logfile", qos: .utility)
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static var size: UInt64 = 0
    /// Set when the app is being uninstalled: nothing more is written.
    nonisolated(unsafe) private static var stopped = false
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func write(_ message: String, at time: Date) {
        queue.async {
            guard !stopped else { return }
            if handle == nil { open() }
            guard let handle else { return }
            let data = Data("\(formatter.string(from: time))  \(message)\n".utf8)
            try? handle.write(contentsOf: data)
            size += UInt64(data.count)
            if size > maxSize { rotate() }
        }
    }

    /// Writes what is pending and nothing after it.
    static func stop() {
        queue.sync {
            try? handle?.close()
            handle = nil
            stopped = true
        }
    }

    /// Waits until every line asked for so far is on the disk.
    static func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    private static func open() {
        let files = FileManager.default
        // The log names windows and camera hosts: for this account's eyes only.
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !files.fileExists(atPath: current.path) {
            files.createFile(atPath: current.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: current)
        size = (try? handle?.seekToEnd()) ?? 0
    }

    private static func rotate() {
        try? handle?.close()
        handle = nil
        let files = FileManager.default
        try? files.removeItem(at: previous)
        try? files.moveItem(at: current, to: previous)
        open()
    }
}

/// Notices a run of the app that did not end by quitting: a crash, a forced quit, a power cut.
/// A file is left while the app runs and taken away when it quits; finding it at launch means
/// the last run ended some other way.
enum RunRecord {
    private static let marker = AppFolder.url.appendingPathComponent("running")

    /// What is known of a last run that ended without quitting.
    struct Problem {
        /// When it started.
        var started: Date?
        /// The crash report macOS wrote for it, when it crashed.
        var report: URL?

        var summary: String {
            let when = started.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short) + " " } ?? L("上次")
            return report == nil
                ? L("%@啟動的那次沒有正常結束（可能是被強制結束、當機或斷電）", when)
                : L("%@啟動的那次當掉了", when)
        }
    }

    /// Call at launch. Reports the last run if it did not end by quitting, and marks this one as running.
    static func begin() -> Problem? {
        let files = FileManager.default
        var problem: Problem?
        if files.fileExists(atPath: marker.path) {
            let started = (try? files.attributesOfItem(atPath: marker.path))?[.modificationDate] as? Date
            problem = Problem(started: started, report: crashReport(since: started ?? .distantPast))
        }
        try? files.createDirectory(at: AppFolder.url, withIntermediateDirectories: true)
        files.createFile(atPath: marker.path, contents: nil)
        return problem
    }

    /// Call when the app quits in the ordinary way.
    static func end() {
        try? FileManager.default.removeItem(at: marker)
    }

    /// The newest crash report macOS wrote for this app after the given time.
    static func crashReport(since: Date) -> URL? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let name = ProcessInfo.processInfo.processName
        let reports = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        return reports
            .filter { $0.lastPathComponent.hasPrefix(name + "-") && ["ips", "crash"].contains($0.pathExtension) }
            .compactMap { url -> (URL, Date)? in
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      date >= since else { return nil }
                return (url, date)
            }
            .max { $0.1 < $1.1 }?.0
    }
}
