import AppKit
import StreamSource
import SwiftUI

/// The system's round question mark, which shows its help beside it.
struct HelpButton<Help: View>: View {
    @ViewBuilder let help: Help
    @State var shown = false

    var body: some View {
        HelpLink { shown.toggle() }
            .controlSize(.small)
            .popover(isPresented: $shown, arrowEdge: .trailing) {
                help
                    .padding(16)
                    .frame(width: 360)
            }
    }
}

/// The tabs above a page of the settings: the same place, and the same room below, on every page.
struct TabBar: ViewModifier {
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: width)
            .frame(maxWidth: .infinity)
            // Below too, so what scrolls does not run up against the tabs.
            .padding(.vertical, 12)
    }
}
// Pieces the pages share.
extension SettingsView {
    /// One line saying how the addresses were understood, so a slip shows before saving.
    @ViewBuilder
    func addressSummary(_ lines: [StreamPlan.Line]) -> some View {
        if !lines.isEmpty {
            let invalid = lines.filter { $0.kind == .invalid }.map { "\($0.number)" }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Self.describe(lines))
                    .foregroundStyle(.secondary)
                if !invalid.isEmpty {
                    Text(L("第 %@ 行看不懂", invalid.joined(separator: L("、"))))
                        .foregroundStyle(.red)
                }
            }
            .font(.callout)
            .lineLimit(2)
        }
    }

    /// A small on-off button. Chosen ones are filled in, in a colour that stays when the window is not in front.
    /// `width` is the least it takes; longer words, as in English, widen it.
    func chip(_ title: String, on: Bool, width: CGFloat, spoken: String? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 5)
                .frame(minWidth: width, minHeight: 22)
                .foregroundStyle(on ? Color.white : Color.secondary)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(on ? Color.blue : Color.gray.opacity(0.2))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken ?? title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A time of day, as minutes since midnight, for a time picker that wants a date.
    static func timeBinding(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                set((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
            }
        )
    }

    static func describe(_ lines: [StreamPlan.Line]) -> String {
        func one(_ kind: StreamPlan.Line.Kind) -> String {
            switch kind {
            case .camera(let qualities): qualities > 1 ? L("攝影機，%@ 種畫質", qualities) : L("攝影機")
            case .youtube: "YouTube"
            case .channel: L("YouTube 頻道")
            case .web: L("網頁")
            case .image: L("圖片")
            case .file: L("清單檔案")
            case .folder: L("圖片資料夾")
            case .invalid: ""
            }
        }
        if lines.count == 1 { return one(lines[0].kind) }
        var parts: [String] = []
        let cameras = lines.filter { if case .camera = $0.kind { return true } else { return false } }
        if !cameras.isEmpty {
            // Which lines carry several resolutions is the thing most easily got wrong.
            let several = cameras.compactMap { line -> String? in
                guard case .camera(let qualities) = line.kind, qualities > 1 else { return nil }
                return L("第 %@ 行 %@ 種畫質", line.number, qualities)
            }
            parts.append(L("攝影機 %@", cameras.count) + (several.isEmpty ? "" : L("（%@）", several.joined(separator: L("、")))))
        }
        for (kind, title) in [(StreamPlan.Line.Kind.youtube, "YouTube"), (.channel, L("YouTube 頻道")), (.web, L("網頁")), (.image, L("圖片"))] {
            let count = lines.filter { $0.kind == kind }.count
            if count > 0 { parts.append("\(title) \(count)") }
        }
        let valid = lines.filter { $0.kind != .invalid }.count
        return L("清單 %@ 筆", valid) + (parts.isEmpty ? "" : L("：##list") + parts.joined(separator: L("、")))
    }

    /// Help text: small and grey, a paragraph per line of `text`.
    func caption(_ text: String) -> some View {
        let paragraphs = text.split(separator: "\n").map(String.init)
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                helpParagraph(paragraph)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Help text under a section, in line with the section's title and rows. What takes more
    /// than a line or two goes in `more`, behind a question mark.
    func footnote(_ text: String, more: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            caption(text)
            if let more {
                HelpButton { caption(more) }
            }
        }
        .padding(.leading, 10)
    }

    /// A paragraph that opens with a short label and a colon gets the label in a stronger weight.
    private func helpParagraph(_ paragraph: String) -> Text {
        // English headings run longer than Chinese ones.
        if let colon = paragraph.range(of: L("：")),
           paragraph.distance(from: paragraph.startIndex, to: colon.lowerBound)
            <= (paragraph[..<colon.lowerBound].unicodeScalars.contains { $0.value >= 0x3000 } ? 8 : 24) {
            return Text(paragraph[..<colon.upperBound]).fontWeight(.semibold).foregroundStyle(.secondary)
                + Text(paragraph[colon.upperBound...]).foregroundStyle(.secondary)
        }
        return Text(paragraph).foregroundStyle(.secondary)
    }
}
