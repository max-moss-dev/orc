import Foundation
import os

/// Logs to the unified log (`script/build_and_run.sh logs`) and to ~/Library/Logs/Orc/orc.log.
enum AppLog {
    private static let logger = Logger(subsystem: "ai.orc.pm", category: "app")
    private static let queue = DispatchQueue(label: "ai.orc.pm.log")

    static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Orc", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("orc.log")
    }()

    static func info(_ message: String) { write("INFO", message) }
    static func error(_ message: String) { write("ERROR", message) }

    /// Records uncaught Objective-C exceptions before the process dies.
    static func install() {
        NSSetUncaughtExceptionHandler { exception in
            AppLog.error("Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "-")\n\(exception.callStackSymbols.joined(separator: "\n"))")
        }
        info("Orc started, pid \(ProcessInfo.processInfo.processIdentifier)")
    }

    private static func write(_ level: String, _ message: String) {
        if level == "ERROR" { logger.error("\(message, privacy: .public)") } else { logger.info("\(message, privacy: .public)") }
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(level)] \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}
