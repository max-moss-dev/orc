import Darwin
import Foundation

/// Read-only system memory metrics. Process RSS is not additive because shared pages can be counted more than once.
enum MemorySnapshotService {
    static func snapshot() throws -> [String: Any] {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw NSError(domain: "MemorySnapshot", code: Int(result)) }
        let page = Double(vm_kernel_page_size)
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let wired = Double(stats.wire_count) * page
        let compressed = Double(stats.compressor_page_count) * page
        let app = max(0, Double(stats.internal_page_count) - Double(stats.purgeable_count)) * page
        let used = min(total, app + wired + compressed)
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapResult = sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,rss=,pcpu=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NSError(domain: "MemorySnapshot", code: Int(process.terminationStatus)) }
        let processes: [[String: Any]] = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n").compactMap { line in
            let fields = line.split(maxSplits: 3, whereSeparator: { $0.isWhitespace })
            guard fields.count == 4, let pid = Int(fields[0]), let rss = Double(fields[1]) else { return nil }
            let path = String(fields[3])
            return ["pid": pid, "name": URL(fileURLWithPath: path).lastPathComponent, "path": path, "memoryBytes": rss * 1024, "cpuPercent": Double(fields[2]) ?? 0]
        }.sorted { ($0["memoryBytes"] as? Double ?? 0) > ($1["memoryBytes"] as? Double ?? 0) }
        return ["totalBytes": total, "usedBytes": used, "availableBytes": max(0, total - used),
                "appBytes": app, "wiredBytes": wired, "compressedBytes": compressed,
                "swapBytes": swapResult == 0 ? Double(swap.xsu_used) : NSNull(),
                "processes": processes, "sampledAt": ISO8601DateFormatter().string(from: Date())]
    }
}
