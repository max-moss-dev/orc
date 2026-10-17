import Darwin
import Foundation

/// Aggregate CPU ticks, sampled between refreshes and normalized across all cores.
enum CPUSnapshotService {
    private static let lock = NSLock()
    private static var previous: [UInt32]?
    static func snapshot() throws -> [String: Any] {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw NSError(domain: "CPU", code: Int(result)) }
        let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
        lock.lock()
        let before = previous
        previous = ticks
        lock.unlock()
        let delta = zip(ticks, before ?? ticks).map { Double($0 &- $1) }
        let total = max(1, delta.reduce(0, +))
        return ["ready": before != nil, "userPercent": delta[0] / total * 100,
                "systemPercent": delta[1] / total * 100, "idlePercent": delta[2] / total * 100,
                "usedPercent": (delta[0] + delta[1] + delta[3]) / total * 100,
                "cores": ProcessInfo.processInfo.activeProcessorCount]
    }
}
