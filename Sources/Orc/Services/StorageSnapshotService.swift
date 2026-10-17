import Foundation

/// Read-only storage metrics for the startup disk and an explicit, bounded home-folder scan.
enum StorageSnapshotService {
    static func snapshot() throws -> [String: Any] {
        let url = FileManager.default.homeDirectoryForCurrentUser
        let values = try url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeNameKey])
        guard let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity else {
            throw NSError(domain: "StorageSnapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "Disk capacity is unavailable."])
        }
        return ["totalBytes": total, "freeBytes": free, "usedBytes": max(0, total - free),
                "availableBytes": values.volumeAvailableCapacityForImportantUsage ?? Int64(free),
                "volumeName": values.volumeName ?? "Mac SSD", "sampledAt": ISO8601DateFormatter().string(from: Date())]
    }

    struct Folder: Sendable {
        let name: String
        let bytes: Int64
    }
    struct Scan: Sendable {
        let folders: [Folder]
        let incomplete: Bool
    }

    static func scanHome() async throws -> Scan {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let deadline = Date().addingTimeInterval(45)
        return await withTaskGroup(of: Scan.self) { group in
            var index = 0
            var rows: [Folder] = []
            var incomplete = false
            func enqueue(_ url: URL) {
                group.addTask {
                    await Task.detached(priority: .utility) { scanFolder(url, deadline: deadline) }.value
                }
            }
            while index < min(4, folders.count) { enqueue(folders[index]); index += 1 }
            while let result = await group.next() {
                rows.append(contentsOf: result.folders)
                incomplete = incomplete || result.incomplete
                if index < folders.count && Date() < deadline {
                    enqueue(folders[index]); index += 1
                }
            }
            return Scan(folders: rows.sorted { $0.bytes > $1.bytes }, incomplete: incomplete || index < folders.count)
        }
    }

    private static func scanFolder(_ folder: URL, deadline: Date) -> Scan {
        let remaining = min(12, deadline.timeIntervalSinceNow)
        guard remaining > 0 else { return Scan(folders: [], incomplete: true) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", folder.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return Scan(folders: [], incomplete: true) }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + remaining, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        let fields = (String(data: data, encoding: .utf8) ?? "").split(separator: "\t", maxSplits: 1)
        guard let first = fields.first, let kb = Int64(first) else { return Scan(folders: [], incomplete: true) }
        return Scan(folders: [Folder(name: folder.lastPathComponent, bytes: kb * 1024)], incomplete: process.terminationStatus != 0)
    }
}
