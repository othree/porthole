import AppKit

/// Keeps the most recent log lines in memory for the debug window. Every line also goes to
/// the log file (see `LogFile`).
final class DebugLog {
    static let shared = DebugLog()
    static let limit = 2000
    private(set) var lines: [String] = []
    /// Called on the main thread with each new line.
    var onAppend: ((String) -> Void)?
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// Safe to call from any thread.
    func add(_ message: String) {
        let now = Date()
        LogFile.write(message, at: now)
        DispatchQueue.main.async { [self] in
            let line = "\(formatter.string(from: now))  \(message)"
            lines.append(line)
            // Trim in batches so appending does not shift the whole array on every line.
            if lines.count > Self.limit + 200 {
                lines.removeFirst(lines.count - Self.limit)
            }
            onAppend?(line)
        }
    }

    func clear() {
        lines.removeAll()
    }
}

func log(_ message: String) {
    DebugLog.shared.add(message)
    // `--log-stdout`: for testing when the screen, and so the debug window, cannot be seen.
    if logToStandardOutput {
        print(message)
        fflush(stdout)
    }
}

private let logToStandardOutput = TestHooks.flag("--log-stdout")

/// A small window that shows the log and a live summary of the stream.
final class DebugWindowController: NSObject, NSWindowDelegate {
    private let window: NSPanel
    private let textView: NSTextView
    private let summary = NSTextField(labelWithString: "")
    private var timer: Timer?
    /// Returns the summary shown above the log, one line per video window. Called once a second while the window is open.
    var summaryProvider: (() -> String)?

    override init() {
        window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 320),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered, defer: true
        )
        let scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as! NSTextView
        super.init()

        window.title = L("Porthole 除錯訊息")
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.minSize = NSSize(width: 360, height: 200)
        window.delegate = self
        if !window.setFrameUsingName("DebugWindow") {
            window.center()
        }
        window.setFrameAutosaveName("DebugWindow")

        textView.isEditable = false
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.backgroundColor = .textBackgroundColor

        summary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        summary.lineBreakMode = .byTruncatingTail
        summary.maximumNumberOfLines = 0 // one line per video window
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let copy = NSButton(title: L("拷貝全部"), target: self, action: #selector(copyAll))
        let clear = NSButton(title: L("清除"), target: self, action: #selector(clearAll))
        let files = NSButton(title: L("記錄檔"), target: self, action: #selector(showLogFiles))
        files.toolTip = L("在 Finder 顯示存下來的記錄，包括上次結束前的")
        for button in [files, copy, clear] {
            button.controlSize = .small
            button.bezelStyle = .rounded
        }
        let buttons = NSStackView(views: [files, copy, clear])
        buttons.spacing = 8
        let content = NSView()
        for view in [summary, buttons, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        buttons.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            summary.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            summary.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            summary.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            buttons.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            // The log starts under whichever is taller: the summary grows with the number of windows.
            scroll.topAnchor.constraint(greaterThanOrEqualTo: summary.bottomAnchor, constant: 8),
            scroll.topAnchor.constraint(greaterThanOrEqualTo: buttons.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        let snug = scroll.topAnchor.constraint(equalTo: content.topAnchor)
        snug.priority = .defaultLow
        snug.isActive = true
        window.contentView = content
    }

    func show() {
        if !window.isVisible {
            textView.string = DebugLog.shared.lines.map { $0 + "\n" }.joined()
            shown = DebugLog.shared.lines.count
            textView.scrollToEndOfDocument(nil)
            DebugLog.shared.onAppend = { [weak self] line in self?.append(line) }
            refreshSummary()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.refreshSummary()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DebugLog.shared.onAppend = nil
        timer?.invalidate()
        timer = nil
    }

    /// How many lines the text view holds.
    private var shown = 0

    private func append(_ line: String) {
        guard let storage = textView.textStorage else { return }
        shown += 1
        if shown > 2 * DebugLog.limit {
            // The log itself keeps only its newest lines; a window left open for days should too.
            textView.string = DebugLog.shared.lines.map { $0 + "\n" }.joined()
            shown = DebugLog.shared.lines.count
            textView.scrollToEndOfDocument(nil)
            return
        }
        // Only follow the log when the user has not scrolled up to read something.
        let visible = textView.visibleRect
        let atBottom = visible.maxY >= textView.bounds.maxY - 20
        storage.append(NSAttributedString(string: line + "\n", attributes: [
            .font: textView.font as Any,
            .foregroundColor: NSColor.textColor,
        ]))
        if atBottom {
            textView.scrollToEndOfDocument(nil)
        }
    }

    private func refreshSummary() {
        summary.stringValue = summaryProvider?() ?? ""
    }

    @objc private func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(DebugLog.shared.lines.joined(separator: "\n"), forType: .string)
    }

    @objc private func showLogFiles() {
        LogFile.flush()
        NSWorkspace.shared.activateFileViewerSelecting([LogFile.current])
    }

    @objc private func clearAll() {
        DebugLog.shared.clear()
        textView.string = ""
        shown = 0
    }
}
