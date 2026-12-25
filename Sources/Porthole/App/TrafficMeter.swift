import Foundation

/// How much the windows receive, and how much of the Mac the app uses, for the menu bar menu.
final class TrafficMeter {
    /// The streams of one kind, local or internet, added up.
    struct Traffic {
        var mbps = 0.0
        var streams = 0

        func title(_ label: String) -> String {
            guard streams > 0 else { return L("%@：無", label) }
            // Megabits per second → gigabytes per day: × 86 400 s ÷ 8 bits ÷ 1000.
            let gigabytes = mbps * 10.8
            let amount = gigabytes >= 1000
                ? String(format: "%.2f TB", gigabytes / 1000)
                : gigabytes >= 10 ? String(format: "%.0f GB", gigabytes) : String(format: "%.1f GB", gigabytes)
            return String(format: LFormat("%@：%.2f Mbps · 每天約 %@"), label, mbps, amount)
        }
    }

    private(set) var internet = Traffic()
    private(set) var local = Traffic()
    private var sampled = ProcessInfo.processInfo.systemUptime
    private var counters: [UUID: Int64] = [:]
    private let resources = ResourceUsage()
    /// Nil until measured, so the placeholder is in the language the app has when it shows.
    private var measuredResources: String?
    var resourceTitle: String { measuredResources ?? L("CPU：測量中…") }

    /// Adds up the bitrate of every window: measured for cameras, as declared by the stream for YouTube.
    /// Streams from the local network and from the internet are counted apart, since only the latter
    /// use the internet connection. Returns false when the last measurement was only a moment ago.
    func measure(_ players: [UUID: PlayerWindowController], includeGPU: Bool) -> Bool {
        // A clock that setting the system time does not move.
        let now = ProcessInfo.processInfo.systemUptime
        let seconds = now - sampled
        guard seconds > 0.5 else { return false }
        var internet = Traffic()
        var local = Traffic()
        var newCounters: [UUID: Int64] = [:]
        for (id, player) in players {
            var rate: Double?
            if let mbps = player.playerMbps {
                rate = mbps
            } else if let count = player.cameraBytesReceived {
                newCounters[id] = count
                // A counter below its last reading belongs to a stream that was restarted.
                let previous = counters[id] ?? count
                rate = Double(count >= previous ? count - previous : 0) * 8 / seconds / 1_000_000
            }
            guard let rate else { continue }
            if player.isLocalNetwork {
                local.mbps += rate
                local.streams += 1
            } else {
                internet.mbps += rate
                internet.streams += 1
            }
        }
        counters = newCounters
        sampled = now
        self.internet = internet
        self.local = local
        if let reading = resources.sample(includeGPU: includeGPU) {
            let gpu = reading.gpu.map { String(format: " · GPU %.1f%%", $0) } ?? ""
            measuredResources = String(
                format: LFormat("CPU %.1f%%%@ · 記憶體 %.0f MB"),
                reading.cpu, gpu, Double(reading.memoryBytes) / 1_048_576
            )
        }
        return true
    }
}
