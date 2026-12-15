import Darwin
import Foundation
import IOKit

/// Measures what this app's own process uses: processor time, graphics processor time and memory.
/// Work done on its behalf by system services (web content, some video decoding) is not included.
final class ResourceUsage {
    struct Reading {
        /// Percent of one processor core, so it can exceed 100.
        var cpu: Double
        /// Percent of the graphics processor's time used by this process itself. Nil when the driver does not list it.
        var gpu: Double?
        /// How busy the graphics processor is with everything on the Mac, in percent.
        var systemGPU: Double?
        var memoryBytes: UInt64
    }

    private var lastCPU: UInt64 = 0
    private var lastGPU: UInt64 = 0
    private var lastTime = ProcessInfo.processInfo.systemUptime
    private var primed = false
    private var gpuPrimed = false
    private let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    /// Usage since the previous call. The first call only sets the starting point.
    ///
    /// - Parameter includeGPU: also read the graphics figures. That means walking the
    ///   driver registry, so it is asked for only while the figures are on screen.
    func sample(includeGPU: Bool) -> Reading? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        // Processor time is counted in the machine's own time units.
        let cpu = UInt64(Double(usage.ri_user_time + usage.ri_system_time) * timebase)
        let graphics = includeGPU ? readGPU() : (mine: nil, busy: nil)
        // A clock that setting the system time does not move.
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = (now - lastTime) * 1_000_000_000
        // The app's own graphics time is a running total: a rate needs two readings in a row.
        let previousGPU = gpuPrimed ? lastGPU : nil
        defer {
            lastCPU = cpu
            lastGPU = graphics.mine ?? 0
            gpuPrimed = graphics.mine != nil
            lastTime = now
            primed = true
        }
        guard primed, elapsed > 0 else { return nil }
        var ownGPU: Double?
        if let total = graphics.mine, let previousGPU {
            ownGPU = Double(total >= previousGPU ? total - previousGPU : 0) / elapsed * 100
        }
        return Reading(
            cpu: Double(cpu &- lastCPU) / elapsed * 100,
            gpu: ownGPU,
            systemGPU: graphics.busy,
            memoryBytes: usage.ri_phys_footprint
        )
    }

    /// Walks the graphics drivers once and reads two things:
    ///
    /// - `mine`: the total graphics processor time this process has used, in nanoseconds, as
    ///   the driver keeps it for each program that talks to it. Nil when it lists nothing for
    ///   this process. Drawing video costs this app almost nothing here: the picture is put
    ///   on screen by the system's window server, and that is where the time is counted.
    /// - `busy`: the processor's own figure for how busy it is, as Activity Monitor's GPU
    ///   history shows.
    private func readGPU() -> (mine: UInt64?, busy: Double?) {
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS else {
            return (nil, nil)
        }
        defer { IOObjectRelease(accelerators) }
        let mine = "pid \(getpid()),"
        var total: UInt64 = 0
        var found = false
        var busiest: Double?
        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            if let statistics = IORegistryEntryCreateCFProperty(
                accelerator, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any],
                let busy = (statistics["Device Utilization %"] as? NSNumber)?.doubleValue {
                busiest = max(busiest ?? 0, busy)
            }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                guard let creator = IORegistryEntryCreateCFProperty(
                    client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? String, creator.hasPrefix(mine) else { continue }
                found = true
                let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [[String: Any]] ?? []
                for entry in usage {
                    total += (entry["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0
                }
            }
        }
        return (found ? total : nil, busiest)
    }
}
