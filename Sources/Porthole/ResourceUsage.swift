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
    private var lastTime = Date()
    private var primed = false
    private let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    /// Usage since the previous call. The first call only sets the starting point.
    func sample() -> Reading? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        // Processor time is counted in the machine's own time units.
        let cpu = UInt64(Double(usage.ri_user_time + usage.ri_system_time) * timebase)
        let gpu = gpuNanoseconds()
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTime) * 1_000_000_000
        defer {
            lastCPU = cpu
            lastGPU = gpu ?? 0
            lastTime = now
            primed = true
        }
        guard primed, elapsed > 0 else { return nil }
        return Reading(
            cpu: Double(cpu &- lastCPU) / elapsed * 100,
            gpu: gpu.map { Double($0 >= lastGPU ? $0 - lastGPU : 0) / elapsed * 100 },
            systemGPU: Self.systemGPUPercent(),
            memoryBytes: usage.ri_phys_footprint
        )
    }

    /// The graphics processor's own figure for how busy it is, as Activity Monitor's GPU history shows.
    private static func systemGPUPercent() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var highest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any],
                let busy = (statistics["Device Utilization %"] as? NSNumber)?.doubleValue
            else { continue }
            highest = max(highest ?? 0, busy)
        }
        return highest
    }

    /// Total graphics processor time this process has used, in nanoseconds, as the graphics
    /// driver keeps it for each program that talks to it. Nil when the driver lists nothing for this process.
    ///
    /// Drawing video costs this app almost nothing here: the picture is put on screen by the
    /// system's window server, and that is where the time is counted.
    private func gpuNanoseconds() -> UInt64? {
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(accelerators) }
        let mine = "pid \(getpid()),"
        var total: UInt64 = 0
        var found = false
        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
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
        return found ? total : nil
    }
}
