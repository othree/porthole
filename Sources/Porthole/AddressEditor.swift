import AppKit
import SwiftUI

/// The field for a window's addresses: several lines that are never folded, with line
/// numbers. One line on screen is one line of text, so it is plain which addresses share a
/// line (the same camera in several resolutions) and which stand on their own.
struct AddressEditor: NSViewRepresentable {
    @Binding var text: String
    /// Lines to mark as not understood, counted from 1.
    var invalidLines: Set<Int>

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSView {
        // The older text system: its layout manager says where each line is, for the numbers.
        let textView = DropTextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel(L("網址"))
        textView.string = text
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textColor = .textColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 2, height: 6)
        // Addresses are not prose: nothing is corrected, curled or turned into a link.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false

        // Lines run on to the right instead of folding.
        let endless = CGFloat.greatestFiniteMagnitude
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: endless, height: endless)
        textView.maxSize = NSSize(width: endless, height: endless)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width, .height]

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        // The numbers have a strip of their own beside the text. (The system's ruler floats
        // over the text on current versions of macOS.)
        let gutter = LineNumberGutter(textView: textView, scrollView: scroll)
        gutter.invalidLines = invalidLines
        context.coordinator.gutter = gutter
        context.coordinator.textView = textView

        let container = NSView()
        for view in [gutter, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            gutter.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            gutter.topAnchor.constraint(equalTo: container.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            gutter.widthAnchor.constraint(equalToConstant: LineNumberGutter.width),
            scroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView, let gutter = context.coordinator.gutter else { return }
        if textView.string != text {
            textView.string = text
        }
        if gutter.invalidLines != invalidLines {
            gutter.invalidLines = invalidLines
        }
        gutter.needsDisplay = true
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AddressEditor
        weak var gutter: LineNumberGutter?
        weak var textView: NSTextView?

        init(_ parent: AddressEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            gutter?.needsDisplay = true
        }
    }
}

/// The strip of line numbers beside the addresses.
final class LineNumberGutter: NSView {
    static let width: CGFloat = 30

    var invalidLines: Set<Int> = [] {
        didSet { needsDisplay = true }
    }

    private weak var textView: NSTextView?

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(frame: .zero)
        // The numbers follow the text as it scrolls.
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func scrolled() {
        needsDisplay = true
    }

    // Top to bottom, like the text.
    override var isFlipped: Bool { true }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    private static let normalAttributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.tertiaryLabelColor,
    ]
    private static let invalidAttributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.systemRed,
    ]

    override func draw(_ dirtyRect: NSRect) {
        guard let textView, let layout = textView.layoutManager else { return }
        let ruleThickness = Self.width
        let text = textView.string as NSString
        let top = convert(NSPoint.zero, from: textView).y + textView.textContainerInset.height
        let lineHeight = layout.defaultLineHeight(for: textView.font ?? Self.font)

        func draw(_ number: Int, at lineTop: CGFloat) {
            let y = top + lineTop
            guard y + lineHeight >= dirtyRect.minY, y <= dirtyRect.maxY else { return }
            let label = NSAttributedString(
                string: "\(number)",
                attributes: invalidLines.contains(number) ? Self.invalidAttributes : Self.normalAttributes
            )
            let size = label.size()
            label.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: y + (lineHeight - size.height) / 2))
        }

        var number = 1
        var index = 0
        var lastTop: CGFloat = -lineHeight
        while index < text.length {
            let line = text.lineRange(for: NSRange(location: index, length: 0))
            let glyph = layout.glyphIndexForCharacter(at: line.location)
            lastTop = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            draw(number, at: lastTop)
            number += 1
            index = NSMaxRange(line)
        }
        // The empty line the cursor sits on after the last line break, or in an empty field.
        if text.length == 0 || text.hasSuffix("\n") {
            draw(number, at: lastTop + lineHeight)
        }
    }
}

/// The address field's text view. Links and files dropped on it go on lines of their own at the end,
/// written the way the field reads them, instead of where the pointer is.
final class DropTextView: NSTextView {
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .URL]
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        // Text moved within the field is an ordinary edit.
        if (sender.draggingSource as? NSTextView) === self { return super.performDragOperation(sender) }
        let urls = Dropped.urls(on: sender.draggingPasteboard)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        let result = Dropped.appending(urls, to: string)
        if !result.refused.isEmpty { NSSound.beep() }
        guard !result.text.isEmpty else { return false }
        // As typing would: it can be undone, and the field's owner hears of it.
        let whole = NSRange(location: 0, length: (string as NSString).length)
        guard shouldChangeText(in: whole, replacementString: result.text) else { return false }
        replaceCharacters(in: whole, with: result.text)
        didChangeText()
        window?.makeFirstResponder(self)
        return true
    }
}
