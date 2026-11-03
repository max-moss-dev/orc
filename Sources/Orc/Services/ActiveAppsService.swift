import AppKit
import CoreGraphics
import Darwin
import Foundation

struct ActiveAppSnapshot: Identifiable {
    var id: Int32 { processID }

    var processID: Int32
    var name: String
    var bundleIdentifier: String?
    var bundleURL: URL?
    var executableURL: URL?
    var launchDate: Date?
    var userName: String?
    var isActive: Bool
    var isHidden: Bool
    var windowCount: Int
    var windows: [ActiveAppWindow]
    var windowTitles: [String]
    var helperProcessCount: Int
    var residentMemoryMB: Double?
    var virtualMemoryMB: Double?
    var cpuPercent: Double?
    var memoryPercent: Double?
    var state: String?
    var elapsedTime: String?
    var isSuspended: Bool

    var displaySubtitle: String {
        var parts: [String] = ["PID \(processID)"]
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            parts.append(bundleIdentifier)
        }
        if helperProcessCount > 0 {
            parts.append("+\(helperProcessCount) helper\(helperProcessCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " • ")
    }
}

struct ActiveAppWindow: Identifiable, Equatable {
    var id: UInt32
    var title: String
}

enum ActiveAppsServiceError: LocalizedError {
    case signalFailed(String)

    var errorDescription: String? {
        switch self {
        case .signalFailed(let message): message
        }
    }
}

final class ActiveAppsService {
    private(set) var suspendedProcessGroups: [Int32: Set<Int32>] = [:]

    var suspendedRootPIDs: Set<Int32> {
        Set(suspendedProcessGroups.keys)
    }

    func snapshots() -> [ActiveAppSnapshot] {
        snapshots(suspended: suspendedRootPIDs)
    }

    /// Safe off the main thread: the suspended set is passed in instead of read from the service.
    func snapshots(suspended: Set<Int32>) -> [ActiveAppSnapshot] {
        let windowsByPID = visibleWindowsByPID()
        let metricsByPID = processMetricsByPID()
        let childrenByParent = Dictionary(grouping: metricsByPID.values, by: \.parentPID)

        return NSWorkspace.shared.runningApplications
            .filter { app in
                app.activationPolicy == .regular && app.processIdentifier > 0
            }
            .map { app in
                let pid = app.processIdentifier
                let windows = windowsByPID[pid, default: []]
                let helperPIDs = descendantPIDs(of: pid, childrenByParent: childrenByParent)
                let relatedPIDs = Set([pid]).union(helperPIDs)
                let relatedMetrics = relatedPIDs.compactMap { metricsByPID[$0] }
                let residentKB = relatedMetrics.reduce(0) { $0 + $1.residentKB }
                let virtualKB = relatedMetrics.reduce(0) { $0 + $1.virtualKB }
                let cpuPercent = relatedMetrics.reduce(0) { $0 + $1.cpuPercent }
                let memoryPercent = relatedMetrics.reduce(0) { $0 + $1.memoryPercent }
                let rootMetrics = metricsByPID[pid]
                return ActiveAppSnapshot(
                    processID: pid,
                    name: app.localizedName ?? app.bundleIdentifier ?? "Unknown App",
                    bundleIdentifier: app.bundleIdentifier,
                    bundleURL: app.bundleURL,
                    executableURL: app.executableURL,
                    launchDate: app.launchDate,
                    userName: rootMetrics?.userName,
                    isActive: app.isActive,
                    isHidden: app.isHidden,
                    windowCount: windows.count,
                    windows: windows.map { ActiveAppWindow(id: $0.windowID, title: $0.title ?? "Window") },
                    windowTitles: windows.compactMap(\.title).filter { !$0.isEmpty },
                    helperProcessCount: helperPIDs.count,
                    residentMemoryMB: residentKB > 0 ? Double(residentKB) / 1024.0 : nil,
                    virtualMemoryMB: virtualKB > 0 ? Double(virtualKB) / 1024.0 : nil,
                    cpuPercent: relatedMetrics.isEmpty ? nil : cpuPercent,
                    memoryPercent: relatedMetrics.isEmpty ? nil : memoryPercent,
                    state: rootMetrics?.state,
                    elapsedTime: rootMetrics?.elapsedTime,
                    isSuspended: suspended.contains(pid)
                )
            }
            .sorted { lhs, rhs in
                if lhs.isSuspended != rhs.isSuspended { return lhs.isSuspended && !rhs.isSuspended }
                if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
                let leftMemory = lhs.residentMemoryMB ?? 0
                let rightMemory = rhs.residentMemoryMB ?? 0
                if leftMemory != rightMemory { return leftMemory > rightMemory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    @discardableResult
    func suspendApplication(rootPID: Int32) throws -> Set<Int32> {
        guard rootPID != getpid() else {
            throw ActiveAppsServiceError.signalFailed("Orc cannot sleep itself.")
        }

        let pids = Set([rootPID]).union(descendantPIDs(of: rootPID))
        try send(SIGSTOP, to: pids)
        suspendedProcessGroups[rootPID] = pids
        return pids
    }

    func resumeApplication(rootPID: Int32) throws {
        let pids = suspendedProcessGroups[rootPID] ?? Set([rootPID])
        try send(SIGCONT, to: pids)
        suspendedProcessGroups[rootPID] = nil
    }

    func resumeAllApplications() {
        for rootPID in Array(suspendedProcessGroups.keys) {
            try? resumeApplication(rootPID: rootPID)
        }
    }

    func closeApplication(rootPID: Int32) throws {
        guard rootPID != getpid() else {
            throw ActiveAppsServiceError.signalFailed("Orc cannot close itself from this mini app.")
        }

        if suspendedProcessGroups[rootPID] != nil {
            try resumeApplication(rootPID: rootPID)
        }

        let pids = Set([rootPID]).union(descendantPIDs(of: rootPID))
        if let app = NSRunningApplication(processIdentifier: rootPID) {
            app.terminate()
        }
        try send(SIGTERM, to: pids)
    }

    private func send(_ signal: Int32, to pids: Set<Int32>) throws {
        var failures: [String] = []
        for pid in pids.sorted() where pid > 0 {
            if Darwin.kill(pid, signal) != 0 {
                failures.append("\(pid): \(String(cString: strerror(errno)))")
            }
        }

        if failures.count == pids.count {
            throw ActiveAppsServiceError.signalFailed("Could not signal any selected process. \(failures.joined(separator: "; "))")
        }
    }

    private func descendantPIDs(of rootPID: Int32) -> Set<Int32> {
        var all: Set<Int32> = []
        var queue = [rootPID]

        while let pid = queue.popLast() {
            let children = childPIDs(of: pid).subtracting(all)
            all.formUnion(children)
            queue.append(contentsOf: children)
        }

        return all
    }

    private func descendantPIDs(of rootPID: Int32, childrenByParent: [Int32: [ProcessMetrics]]) -> Set<Int32> {
        var all: Set<Int32> = []
        var queue = [rootPID]

        while let pid = queue.popLast() {
            let children = Set(childrenByParent[pid, default: []].map(\.pid)).subtracting(all)
            all.formUnion(children)
            queue.append(contentsOf: children)
        }

        return all
    }

    private func childPIDs(of pid: Int32) -> Set<Int32> {
        let output = runAndCapture("/usr/bin/pgrep", arguments: ["-P", String(pid)])
        return Set(output
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
    }

    private func visibleWindowsByPID() -> [Int32: [VisibleWindow]] {
        guard let rawWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }

        var windows: [Int32: [VisibleWindow]] = [:]
        for rawWindow in rawWindows {
            guard
                let pid = rawWindow[kCGWindowOwnerPID as String] as? Int32,
                let layer = rawWindow[kCGWindowLayer as String] as? Int,
                layer == 0
            else { continue }

            let title = rawWindow[kCGWindowName as String] as? String
            let windowID = rawWindow[kCGWindowNumber as String] as? UInt32 ?? 0
            windows[pid, default: []].append(VisibleWindow(windowID: windowID, title: title))
        }
        return windows
    }

    private func processMetricsByPID() -> [Int32: ProcessMetrics] {
        let output = runAndCapture("/bin/ps", arguments: ["-axo", "pid=,ppid=,rss=,vsz=,pcpu=,pmem=,state=,etime=,user="])
        var metrics: [Int32: ProcessMetrics] = [:]

        for line in output.split(whereSeparator: \.isNewline) {
            let columns = line.split(whereSeparator: \.isWhitespace)
            guard columns.count >= 9,
                  let pid = Int32(columns[0]),
                  let parentPID = Int32(columns[1]),
                  let residentKB = Int(columns[2]),
                  let virtualKB = Int(columns[3]),
                  let cpuPercent = Double(columns[4]),
                  let memoryPercent = Double(columns[5])
            else { continue }
            metrics[pid] = ProcessMetrics(
                pid: pid,
                parentPID: parentPID,
                residentKB: residentKB,
                virtualKB: virtualKB,
                cpuPercent: cpuPercent,
                memoryPercent: memoryPercent,
                state: String(columns[6]),
                elapsedTime: String(columns[7]),
                userName: String(columns[8])
            )
        }

        return metrics
    }

    private func runAndCapture(_ executablePath: String, arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            // Drain before waiting: a full ps output pipe otherwise blocks the entire UI.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}

private struct VisibleWindow {
    var windowID: UInt32
    var title: String?
}

private struct ProcessMetrics {
    var pid: Int32
    var parentPID: Int32
    var residentKB: Int
    var virtualKB: Int
    var cpuPercent: Double
    var memoryPercent: Double
    var state: String
    var elapsedTime: String
    var userName: String
}
