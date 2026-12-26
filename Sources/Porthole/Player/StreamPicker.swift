import AppKit
import StreamSource
import SwiftUI

/// What the stream picker shows. The window's controller keeps it current.
final class StreamPickerModel: ObservableObject {
    @Published var choices: [PlayerWindowController.Choice] = []
    @Published var current: String?
    @Published var refreshing = false
    /// Set for a YouTube channel, whose list can be fetched again.
    var onRefresh: (() -> Void)?
    var onPick: (String) -> Void = { _ in }
}

extension StreamChoice.Section {
    /// The channel's name, or what the streams that belong to no listed channel go under.
    var heading: String { channel?.name ?? L("個別加入") }
}

/// A grid of the streams a window can switch to, each with its cover image.
struct StreamPickerView: View {
    @ObservedObject var model: StreamPickerModel
    /// The card keyboard focus is on, ringed, since the plain button style draws no focus ring.
    @FocusState private var focused: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                if model.choices.isEmpty {
                    Text(model.refreshing ? L("正在取得清單…") : L("目前沒有可以選的串流"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                }
                let sections = StreamChoice.sections(of: model.choices)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168, maximum: 240), spacing: 14)], alignment: .leading, spacing: 14) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.choices) { card($0) }
                        } header: {
                            // One channel, or one plain list, needs no heading.
                            if sections.count > 1 {
                                Text(section.heading)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .padding(.top, section.id == sections.first?.id ? 0 : 10)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }
                .padding(16)
            }
            if model.onRefresh != nil {
                Divider()
                HStack {
                    Text(L("%@ 個串流", model.choices.count))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.refreshing {
                        ProgressView().controlSize(.small)
                    }
                    Button(L("重新整理")) { model.onRefresh?() }
                        .disabled(model.refreshing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .frame(minWidth: 400, minHeight: 300)
    }

    private func card(_ choice: StreamChoice) -> some View {
        Button { model.onPick(choice.key) } label: {
            StreamCard(choice: choice, isCurrent: choice.key == model.current)
        }
        .buttonStyle(.plain)
        .focused($focused, equals: choice.key)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .padding(-3)
                .opacity(focused == choice.key ? 1 : 0)
        )
        .accessibilityAddTraits(choice.key == model.current ? .isSelected : [])
        .contextMenu {
            if let url = choice.url {
                Button(choice.isCamera ? L("用預設 app 開啟串流") : L("在瀏覽器開啟")) {
                    if !NSWorkspace.shared.open(url) {
                        log(L("無法開啟 %@ 網址：沒有可以處理它的 app", url.scheme ?? ""))
                    }
                }
                Button(L("拷貝網址")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
                Divider()
            }
            Button(L("在視窗播放")) { model.onPick(choice.key) }
        }
    }
}

private struct StreamCard: View {
    let choice: PlayerWindowController.Choice
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isCurrent ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isCurrent ? 3 : 1)
                )
                .overlay(alignment: .topLeading) {
                    if isCurrent {
                        Text(L("播放中"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                            .padding(6)
                    }
                }
            Text(choice.title)
                .font(.callout)
                .fontWeight(isCurrent ? .semibold : .regular)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var cover: some View {
        if let url = choice.thumbnail {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    placeholder
                }
            }
        } else {
            placeholder
        }
    }

    /// For cameras and web pages, which have no cover image.
    private var placeholder: some View {
        ZStack {
            Color.primary.opacity(0.08)
            Image(systemName: symbol)
                .accessibilityHidden(true)
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
        }
    }

    private var symbol: String {
        switch choice.source {
        case .rtsp: "video"
        case .web: "globe"
        case .image: "photo"
        default: "play.rectangle"
        }
    }
}

/// The picker's window. One per video window, made when asked for and let go when closed,
/// with the covers of what may be dozens of streams.
final class StreamPickerWindow: NSObject, NSWindowDelegate {
    let model = StreamPickerModel()
    private var window: NSWindow?
    /// Where it was when last closed, to open there again.
    private var lastFrame: NSRect?

    var isOpen: Bool { window?.isVisible == true }

    func show(title: String) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 460),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: StreamPickerView(model: model))
            window.setContentSize(NSSize(width: 600, height: 460))
            // The screen it was on may be gone.
            if let lastFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(lastFrame) }) {
                window.setFrame(lastFrame, display: false)
            } else {
                window.center()
            }
            window.delegate = self
            self.window = window
        }
        window?.title = title
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = window else { return }
        lastFrame = closing.frame
        window = nil
        // It may be closing from a click on one of its own buttons, so it outlives this turn.
        DispatchQueue.main.async { withExtendedLifetime(closing) {} }
    }
}
