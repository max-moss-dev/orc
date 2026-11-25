import AppKit
import CryptoKit
import Security
import Foundation

/// Runs the optional per-app helper process declared in a web app manifest.
/// Each backend listens on a loopback port Orc picks (ORC_APP_PORT); the page
/// reaches it through `orc.backend.fetch` or loads its UI from it (`servesUI`).
@MainActor
final class MiniAppBackendService {
    static let shared = MiniAppBackendService()

    enum BackendError: LocalizedError {
        case missingBackend
        case runtimeNotFound(String)
        case declined
        case exited(String)
        case notReady(String)
        case sandboxUnavailable
        case invalidRequest(String)

        var errorDescription: String? {
            switch self {
            case .missingBackend: "This app has no backend."
            case .runtimeNotFound(let runtime): "\(runtime) is not installed or not on PATH."
            case .declined: "Running this app's backend was not allowed."
            case .exited(let logs): "The app backend stopped.\n" + logs
            case .notReady(let logs): "The app backend did not start listening in time.\n" + logs
            case .invalidRequest(let message): message
            case .sandboxUnavailable: "App backends only run inside the macOS sandbox, but /usr/bin/sandbox-exec is missing. The backend was not started."
            }
        }
    }

    private final class Instance {
        let process: Process
        let port: Int
        /// A random secret for this run; the backend can require it so other local programs cannot call it.
        let token: String
        let startedAt = Date()
        init(process: Process, port: Int, token: String) {
            self.process = process
            self.port = port
            self.token = token
        }
    }

    private var instances: [String: Instance] = [:]
    private var starting: [String: Task<Int, Error>] = [:]
    private var logs: [String: [String]] = [:]
    private var lastExit: [String: String] = [:]
    private let approvalsKey = "OrcApprovedMiniAppBackends"
    /// The port each app's backend had last, so a restart keeps it: pages of the app (the main page, its island page)
    /// keep one origin, so their calls stay allowed and they share localStorage.
    private let portsKey = "OrcMiniAppBackendPorts"
    /// Every port Orc gave each app's backend in this run; a page still on an older one is the app's own page.
    private var usedPorts: [String: Set<Int>] = [:]

    /// True when `port` is, or was in this run, the port of this app's backend.
    func isOwnPort(_ port: Int?, runtimeID: String?) -> Bool {
        guard let port, let runtimeID else { return false }
        return self.port(for: runtimeID) == port || usedPorts[runtimeID]?.contains(port) == true
    }

    /// Process ids of the backends this Orc started, so the next launch can stop the ones a hard quit left running.
    private let pidsKey = "OrcMiniAppBackendPIDs"
    private var reaped = false

    /// Stops backends an earlier Orc started and left running (a crash or a forced quit kills Orc but not its children,
    /// which then belong to launchd). Only processes that still match what Orc started are stopped.
    private func reapOrphans() async {
        guard !reaped else { return }
        reaped = true
        let saved = UserDefaults.standard.dictionary(forKey: pidsKey) as? [String: [String: Any]] ?? [:]
        UserDefaults.standard.removeObject(forKey: pidsKey)
        var stopped: [Int32] = []
        for (runtimeID, info) in saved {
            guard let pid = (info["pid"] as? NSNumber)?.int32Value, let started = (info["started"] as? NSNumber)?.doubleValue,
                  let process = Self.processInfo(pid), process.parent == 1,
                  abs(process.started - started) < 5 else { continue }
            kill(pid, SIGTERM)
            stopped.append(pid)
            LogStore.shared.record(.info, source: "backend", app: runtimeID, "Stopped a backend left running by an earlier Orc (pid \(pid))")
        }
        guard !stopped.isEmpty else { return }
        try? await Task.sleep(nanoseconds: 500_000_000)
        for pid in stopped where Self.processInfo(pid) != nil { kill(pid, SIGKILL) }
    }

    private func rememberProcess(_ process: Process, runtimeID: String) {
        var saved = UserDefaults.standard.dictionary(forKey: pidsKey) as? [String: [String: Any]] ?? [:]
        let started = Self.processInfo(process.processIdentifier)?.started ?? Date().timeIntervalSince1970
        saved[runtimeID] = ["pid": NSNumber(value: process.processIdentifier), "started": NSNumber(value: started)]
        UserDefaults.standard.set(saved, forKey: pidsKey)
    }

    /// The parent and start time (seconds since 1970) of a running process.
    private static func processInfo(_ pid: Int32) -> (parent: Int32, started: Double)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return (info.kp_eproc.e_ppid, Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }

    /// The app's last port when it is free (a backend that was just stopped can hold it for a moment), else a new one.
    private func choosePort(for runtimeID: String) async throws -> Int {
        let saved = (UserDefaults.standard.dictionary(forKey: portsKey) as? [String: Int])?[runtimeID]
        if let saved {
            for attempt in 0..<8 {
                if Self.isFree(port: saved) { return saved }
                if attempt < 7 { try await Task.sleep(nanoseconds: 250_000_000) }
            }
        }
        return try Self.freePort()
    }

    private func remember(port: Int, for runtimeID: String) {
        var ports = UserDefaults.standard.dictionary(forKey: portsKey) as? [String: Int] ?? [:]
        ports[runtimeID] = port
        UserDefaults.standard.set(ports, forKey: portsKey)
        usedPorts[runtimeID, default: []].insert(port)
    }

    // MARK: Lifecycle

    func ensureRunning(_ app: MiniAppDefinition, dataDirectory: URL) async throws -> Int {
        guard let runtimeID = app.runtimeID else { throw BackendError.missingBackend }
        if let instance = instances[runtimeID], instance.process.isRunning { return instance.port }
        if let task = starting[runtimeID] { return try await task.value }
        let task = Task { @MainActor in try await self.start(app, dataDirectory: dataDirectory) }
        starting[runtimeID] = task
        defer { starting[runtimeID] = nil }
        return try await task.value
    }

    func port(for runtimeID: String?) -> Int? {
        guard let runtimeID, let instance = instances[runtimeID], instance.process.isRunning else { return nil }
        return instance.port
    }

    func stop(runtimeID: String) {
        guard let instance = instances.removeValue(forKey: runtimeID) else { return }
        let process = instance.process
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    func stopAll() {
        for runtimeID in Array(instances.keys) { stop(runtimeID: runtimeID) }
    }

    func status(runtimeID: String?, manifest: RuntimeWebAppManifest) -> [String: Any] {
        var result: [String: Any] = ["hasBackend": manifest.backend != nil, "running": false]
        if let backend = manifest.backend {
            result["runtime"] = backend.runtime
            result["entry"] = backend.entry
            result["servesUI"] = backend.servesUI
        }
        if let runtimeID, let instance = instances[runtimeID], instance.process.isRunning {
            result["running"] = true
            result["port"] = instance.port
            result["pid"] = Int(instance.process.processIdentifier)
            result["startedAt"] = ISO8601DateFormatter().string(from: instance.startedAt)
        }
        if let runtimeID, let exit = lastExit[runtimeID] { result["lastExit"] = exit }
        return result
    }

    func recentLogs(runtimeID: String?) -> [String] {
        runtimeID.flatMap { logs[$0] } ?? []
    }

    private func start(_ app: MiniAppDefinition, dataDirectory: URL) async throws -> Int {
        guard let runtimeID = app.runtimeID,
              let manifest = app.runtimeWebManifest,
              let backend = manifest.backend,
              let folderPath = app.runtimeFolderPath else { throw BackendError.missingBackend }
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        guard ChatMiniAppArtifact.isSafeRelativePath(backend.entry),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent(backend.entry).path) else {
            throw BackendError.invalidRequest("Backend entry file \(backend.entry) is missing.")
        }
        guard RuntimeWebAppBackend.supportedRuntimes.contains(backend.runtime),
              let executable = Self.resolveExecutable(backend.runtime) else {
            throw BackendError.runtimeNotFound(backend.runtime)
        }
        guard AppSandbox.isAvailable else { throw BackendError.sandboxUnavailable }
        try await approveIfNeeded(app: app, runtimeID: runtimeID, folder: folder, backend: backend, executable: executable)

        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        await reapOrphans()
        let port = try await choosePort(for: runtimeID)
        remember(port: port, for: runtimeID)
        let process = Process()
        // Deno can scope the app: files only in its own folder and data directory, no subprocesses or FFI.
        let extraReads = manifest.permissions.contains(.agentSessionsRead) ? AppSandbox.agentSessionFolders() : []
        let denoFlags = ["run", "--allow-net", "--allow-env",
                         "--allow-read=" + ([folder.path, dataDirectory.path] + extraReads).joined(separator: ","),
                         "--allow-write=\(dataDirectory.path)"]
        let runtimeArguments = (backend.runtime == "deno" ? denoFlags : []) + [backend.entry] + backend.args
        // Reads limited to the app folder, data folder and the runtime's install tree; writes only to the data folder and temp.
        let profile = AppSandbox.backendProfile(appFolder: folder.path, dataFolder: dataDirectory.path, executable: executable,
                                                extraReadable: extraReads)
        let wrapped = AppSandbox.wrap(executable: executable, arguments: runtimeArguments, profile: profile)
        process.executableURL = URL(fileURLWithPath: wrapped.executable)
        process.arguments = wrapped.arguments
        process.currentDirectoryURL = folder
        var environment = CLIEnvironment.build(forExecutableAtPath: executable)
        let token = Self.makeToken()
        environment["ORC_APP_PORT"] = String(port)
        environment["ORC_APP_TOKEN"] = token
        environment["PORT"] = String(port)
        environment["ORC_APP_ID"] = runtimeID
        environment["ORC_APP_DIR"] = folder.path
        environment["ORC_APP_DATA"] = dataDirectory.path
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        logs[runtimeID] = []
        lastExit[runtimeID] = nil
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.appendLog(text, runtimeID: runtimeID) }
        }
        process.terminationHandler = { [weak self] process in
            pipe.fileHandleForReading.readabilityHandler = nil
            let status = process.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                self.lastExit[runtimeID] = "Exited with status \(status) at " + ISO8601DateFormatter().string(from: Date())
                LogStore.shared.record(status == 0 ? .info : .error, source: "backend", app: runtimeID, "Backend exited with status \(status)")
                if self.instances[runtimeID]?.process === process { self.instances[runtimeID] = nil }
            }
        }
        try process.run()
        rememberProcess(process, runtimeID: runtimeID)
        instances[runtimeID] = Instance(process: process, port: port, token: token)
        LogStore.shared.record(.info, source: "backend", app: runtimeID, "Backend started on port \(port)")

        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            guard process.isRunning else { throw BackendError.exited(logTail(runtimeID)) }
            if await Self.isListening(port: port) {
                // Pages of the app still on an older port follow the backend to the new one.
                SurfacePages.backendMoved(appID: app.id, port: port)
                return port
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        stop(runtimeID: runtimeID)
        throw BackendError.notReady(logTail(runtimeID))
    }

    private func appendLog(_ text: String, runtimeID: String) {
        var lines = logs[runtimeID] ?? []
        let fresh = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        for line in fresh {
            let failed = line.range(of: #"\b(error|exception|uncaught|fatal|ECONN\w*|EADDRINUSE)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            LogStore.shared.record(failed ? .error : .info, source: "backend", app: runtimeID, line)
        }
        lines.append(contentsOf: fresh)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        logs[runtimeID] = lines
    }

    private func logTail(_ runtimeID: String) -> String {
        (logs[runtimeID] ?? []).suffix(20).joined(separator: "\n")
    }

    // MARK: Requests

    func request(_ app: MiniAppDefinition, dataDirectory: URL, params: [String: Any]) async throws -> [String: Any] {
        let path = params["path"] as? String ?? "/"
        guard path.hasPrefix("/"), !path.hasPrefix("//") else {
            throw BackendError.invalidRequest("Backend path must start with /")
        }
        let port = try await ensureRunning(app, dataDirectory: dataDirectory)
        guard let url = URL(string: "http://127.0.0.1:\(port)" + path) else {
            throw BackendError.invalidRequest("Invalid backend path")
        }
        var request = URLRequest(url: url)
        request.httpMethod = (params["method"] as? String ?? "GET").uppercased()
        request.timeoutInterval = min(max(params["timeout"] as? Double ?? 60, 1), 600)
        for (key, value) in params["headers"] as? [String: String] ?? [:] {
            request.setValue(value, forHTTPHeaderField: key)
        }
        // Set after the page's headers, so a page cannot replace it.
        if let token = instances[app.runtimeID ?? ""]?.token { request.setValue(token, forHTTPHeaderField: "X-Orc-Token") }
        if let body = params["body"] as? String { request.httpBody = Data(body.utf8) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard data.count <= 25_000_000 else { throw BackendError.invalidRequest("Backend response is larger than 25 MB") }
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] { headers[String(describing: key).lowercased()] = String(describing: value) }
        var result: [String: Any] = ["status": http?.statusCode ?? 0, "headers": headers]
        if let text = String(data: data, encoding: .utf8) {
            result["body"] = text
            result["bodyEncoding"] = "utf8"
        } else {
            result["body"] = data.base64EncodedString()
            result["bodyEncoding"] = "base64"
        }
        return result
    }

    // MARK: Approval

    /// The user approves each exact set of app files once; any change asks again.
    private func approveIfNeeded(app: MiniAppDefinition, runtimeID: String, folder: URL,
                                 backend: RuntimeWebAppBackend, executable: String) async throws {
        let fingerprint = Self.fingerprint(of: folder)
        var approvals = UserDefaults.standard.dictionary(forKey: approvalsKey) as? [String: String] ?? [:]
        if approvals[runtimeID] == fingerprint { return }
        let command = "\(executable) \(backend.entry) \(backend.args.joined(separator: " "))".trimmingCharacters(in: .whitespaces)
        // The island asks first and waits for the answer; Details (or no island) shows the full macOS alert.
        var allowed: Bool?
        let answer = await IslandService.shared.ask(
            title: "Allow “\(app.name)” to run its backend?",
            body: "Runs \(backend.entry) with \((executable as NSString).lastPathComponent) in a sandbox: it reads its own folder\(Self.extraReadNote(app)), writes its data folder and can use the network. Orc asks again when the app's files change.",
            icon: "lock.shield.fill", appID: app.id,
            actions: [.init(id: "allow", title: "Allow", icon: "checkmark"),
                      .init(id: "deny", title: "Don’t Allow", icon: "xmark"),
                      .init(id: "details", title: "Details…", icon: "info.circle")])
        switch answer {
        case "allow": allowed = true
        case "deny", "dismiss": allowed = false
        default: allowed = nil
        }
        if allowed == nil { allowed = alertApproval(app: app, folder: folder, command: command) }
        guard allowed == true else { throw BackendError.declined }
        approvals[runtimeID] = fingerprint
        UserDefaults.standard.set(approvals, forKey: approvalsKey)
    }

    /// Names the extra folders a permission lets the backend read, for the approval texts.
    private static func extraReadNote(_ app: MiniAppDefinition) -> String {
        guard app.runtimeWebManifest?.permissions.contains(.agentSessionsRead) == true else { return "" }
        return ", Claude Code and Codex session logs (~/.claude/projects, ~/.codex/sessions, read only)"
    }

    private func alertApproval(app: MiniAppDefinition, folder: URL, command: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Allow “\(app.name)” to run its backend?"
        alert.informativeText = """
        This app includes a local program. It runs in a sandbox that limits file access to its own folder (read only)\(Self.extraReadNote(app)) and its data folder (read and write); the rest of your home folder is off limits. It can use the network.

        Command: \(command)
        Folder: \(folder.path)

        Orc asks again whenever the app's files change.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Don’t Allow")
        alert.addButton(withTitle: "Allow")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func fingerprint(of folder: URL) -> String {
        var hasher = SHA256()
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsHiddenFiles])
        let files = (enumerator?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.path < $1.path }
        for file in files {
            hasher.update(data: Data(file.path.dropFirst(folder.path.count).utf8))
            if let data = try? Data(contentsOf: file) { hasher.update(data: data) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Helpers

    static func resolveExecutable(_ name: String) -> String? { CLILocator.find(name) }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return UUID().uuidString + UUID().uuidString }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// True when nothing listens on `port` on the loopback address (a bind succeeds).
    private static func isFree(port: Int) -> Bool {
        guard (1024...65535).contains(port) else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        // Like the backend's own server (Node sets it too): old connections in TIME_WAIT do not block the port.
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 }
        }
    }

    private static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BackendError.invalidRequest("Could not reserve a local port") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else { throw BackendError.invalidRequest("Could not reserve a local port") }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private static func isListening(port: Int) async -> Bool {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        request.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: request)) != nil
    }
}
