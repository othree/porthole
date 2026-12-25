import AppKit

/// When a window is shown: on some days of the week, between two times of day.
/// A range that ends at or before it starts runs past midnight into the next day
/// (22:00–07:00), and belongs to the day it starts on. The same start and end means all day.
struct ShowSchedule: Codable, Equatable {
    /// What happens outside the times.
    enum Mode: String, Codable, CaseIterable {
        /// The window is put away and stops.
        case show
        /// The window stays; what was playing pauses, and plays again when the times come round.
        case play

        var title: String {
            switch self {
            case .show: L("隱藏並停止")
            case .play: L("暫停播放")
            }
        }
    }

    var mode: Mode = .show
    /// Days as `Calendar` counts them: 1 is Sunday, 7 is Saturday.
    var days: Set<Int> = Set(1...7)
    /// Minutes since midnight.
    var start = 18 * 60
    var end = 23 * 60

    func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday else { return true }
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let yesterday = weekday == 1 ? 7 : weekday - 1
        if start == end { return days.contains(weekday) }
        if start < end { return days.contains(weekday) && minute >= start && minute < end }
        return (days.contains(weekday) && minute >= start) || (days.contains(yesterday) && minute < end)
    }

    static func time(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static let dayNames = [L("日"), L("一"), L("二"), L("三"), L("四"), L("五"), L("六")]

    var summary: String {
        let dayText: String
        switch days {
        case Set(1...7): dayText = L("每天")
        case Set(2...6): dayText = L("週一到週五")
        case [1, 7]: dayText = L("週末")
        default:
            let valid = days.filter { (1...7).contains($0) }.sorted()
            if valid.isEmpty { return L("不顯示") }
            dayText = L("週") + valid.map { Self.dayNames[$0 - 1] }.joined(separator: L("、"))
        }
        if start == end { return dayText + L("整天") }
        return "\(dayText) \(Self.time(start))–\(Self.time(end))" + (end < start ? L("（隔天）") : "")
    }
}

extension ShowSchedule {
    private enum Keys: String, CodingKey { case mode, days, start, end }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        // Kept before there was a choice: those hide.
        mode = (try? values.decodeIfPresent(Mode.self, forKey: .mode)) ?? .show
        days = try values.decodeIfPresent(Set<Int>.self, forKey: .days) ?? Set(1...7)
        start = try values.decodeIfPresent(Int.self, forKey: .start) ?? 18 * 60
        end = try values.decodeIfPresent(Int.self, forKey: .end) ?? 23 * 60
    }

    /// Whether the window is to pause now rather than play.
    func pauses(at date: Date) -> Bool { mode == .play && !isActive(at: date) }
    /// Whether the window is to be put away now.
    func hides(at date: Date) -> Bool { mode == .show && !isActive(at: date) }
}
