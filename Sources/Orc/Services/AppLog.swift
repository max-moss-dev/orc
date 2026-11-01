import Foundation
import os

/// Logs to the unified log (`script/build_and_run.sh logs`), to ~/Library/Logs/Orc/orc.log and to the structured `LogStore`
/// (~/Library/Logs/Orc/orc.jsonl, shown in the Logs panel and readable by the chat).
enum AppLog {
    private static let logger = Logger(subsystem: "ai.orc.pm", category: "app")
    private static let queue = DispatchQueue(label: "ai.orc.pm.log")

    static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Orc", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("orc.log")
    }()

    static func info(_ message: String, source: String = "host", app: String? = nil) { write(.info, message, source: source, app: app) }
    static func warn(_ message: String, source: String = "host", app: String? = nil) { write(.warn, message, source: source, app: app) }
    static func error(_ message: String, source: String = "host", app: String? = nil) { write(.error, message, source: source, app: app) }

    /// Records uncaught Objective-C exceptions before the process dies.
    static func install() {
        NSSetUncaughtExceptionHandler { exception in
            AppLog.error("Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "-")\n\(exception.callStackSymbols.joined(separator: "\n"))")
        }
        info("Orc started, pid \(ProcessInfo.processInfo.processIdentifier)")
    }

    private static func write(_ level: LogLevel, _ message: String, source: String, app: String?) {
        LogStore.shared.record(level, source: source, app: app, message)
        if level == .error { logger.error("\(message, privacy: .public)") } else { logger.info("\(message, privacy: .public)") }
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(level.rawValue.uppercased())] \(LogRedactor.redact(message))\n"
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
