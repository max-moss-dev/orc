import Darwin
import Foundation

/// A program outside Orc that shows its processes in the island (a script with `orc-island`, an agent's hooks). The user
/// allows or refuses it once; the answer is kept in the settings, and Settings in the island can change it later.
struct IslandSource: Codable, Equatable, Sendable {
    var id: UUID
    /// The name the program gives itself, such as "claude-code".
    var key: String
    var name: String
    var icon: String
    var allowed: Bool
}

/// Lets programs outside Orc show processes in the island, without a mini app. They talk to a Unix socket in Orc's
/// support folder that only this user can open (`island.sock`, mode 0600), one JSON object per line, usually through the
/// `orc-island` command Orc writes next to it (`bin/orc-island`):
///
///     {"op": "update", "source": "my-script", "name": "My script", "id": "build", "title": "Building", "progress": 0.4}
///     {"op": "end", "source": "my-script", "id": "build"}
///     {"op": "ask", "source": "my-script", "id": "deploy", "title": "Deploy?", "actions": [{"id": "yes", "title": "Deploy"}], "timeout": 60}
///     {"op": "hook", "source": "claude-code", "payload": { …the hook's own input… }}
///
/// The fields besides `op`, `source`, `name` and `icon` are those of `orc.island.update`. `ask` waits for a button and
/// answers `{"ok": true, "action": "yes"}` (or `null` after the timeout or a dismiss). `hook` turns an agent's hook
/// event into processes (see `ClaudeCodeHooks`) and answers with the text the hook should print, often nothing.
/// The first message from a new source asks the user whether to allow it; until then its messages wait.
@MainActor
final class IslandIngress {
    static let shared = IslandIngress()

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OrcPM", isDirectory: true)
    }
    static var socketURL: URL { folder.appendingPathComponent("island.sock") }
    static var commandURL: URL { folder.appendingPathComponent("bin/orc-island") }

    private var server: IslandSocketServer?
    /// Sources that wrote before the user answered, with what they sent meanwhile (the newest few).
    private var pending: [String: (source: IslandSource, queued: [[String: Any]])] = [:]
    /// `ask`s and permission requests waiting for a button, by "source id/process id".
    private struct Waiter {
        let token = UUID()
        let continuation: CheckedContinuation<String?, Never>
        let matchesTool: (([String: Any]) -> Bool)?
    }
    private var waiters: [String: Waiter] = [:]
    private let claude = ClaudeCodeHooks()
    private var browserLeases: [String: Task<Void, Never>] = [:]

    private init() {}

    static let permissionKey = "orc-permission"

    private var sources: [IslandSource] { AppStore.shared.settings.islandSources ?? [] }

    /// Every outside source the island may hold processes for (allowed ones, and those waiting for an answer).
    var sourceIDs: Set<UUID> { Set(sources.filter(\.allowed).map(\.id)).union(pending.values.map(\.source.id)) }

    var agentSourceIDs: Set<UUID> {
        Set(sources.filter { $0.allowed && ["claude-code", "codex"].contains($0.key) }.map(\.id))
    }

    func handles(_ id: UUID) -> Bool { sourceIDs.contains(id) || sources.contains { $0.id == id } }

    func source(_ id: UUID) -> IslandSource? { sources.first { $0.id == id } ?? pending.values.first { $0.source.id == id }?.source }

    // MARK: Start

    func start() {
        guard server == nil else { return }
        do {
            try FileManager.default.createDirectory(at: Self.commandURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.commandScript.write(to: Self.commandURL, atomically: true, encoding: .utf8)
            try ShellIntegration.writeScript()
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.commandURL.path)
            let server = IslandSocketServer(path: Self.socketURL.path) { message in
                await IslandIngress.shared.handle(message)
            }
            try server.start()
            self.server = server
        } catch {
            AppLog.error("Island socket did not start: \(error.localizedDescription)", source: "island")
        }
        do {
            try ClaudeCodeHooks.installContinuationHooksIfNeeded()
        } catch {
            AppLog.error("Claude Code continuation hooks could not be updated: \(error.localizedDescription)", source: "island")
        }
    }

    // MARK: Messages

    /// The reply line for one message.
    func handle(_ message: [String: Any]) async -> String {
        guard let key = (message["source"] as? String).flatMap(Self.validKey) else { return Self.reply(error: "source must be 1–40 of a-z, 0-9 and -") }
        let op = message["op"] as? String ?? "update"
        // Library saves from the Chrome extension need no island source (see BrowserMediaIngress).
        if key == "browser-media", op == "mediaSave" || op == "mediaGroups" {
            return await BrowserMediaIngress.handle(op: op, message: message)
        }
        guard let source = admit(key: key, message: message) else {
            // Refused by the user, or still waiting for an answer: nothing shows, and hooks carry on as if Orc were not there.
            return op == "hook" ? "" : Self.reply(error: "not allowed in the island yet")
        }
        switch op {
        case "browserUpdate", "browserEnd":
            return browserActivity(op: op, source: source, message: message)
        case "update":
            do {
                IslandService.shared.update(appID: source.id, key: IslandContent.key(from: message), content: try IslandContent(params: message))
                return Self.reply()
            } catch { return Self.reply(error: error.localizedDescription) }
        case "end":
            IslandService.shared.end(appID: source.id, key: message["id"] == nil ? nil : IslandContent.key(from: message))
            return Self.reply()
        case "ask":
            guard let content = try? IslandContent(params: message), !content.actions.isEmpty else { return Self.reply(error: "ask needs a title and actions") }
            let key = IslandContent.key(from: message)
            let timeout = min(max((message["timeout"] as? NSNumber)?.doubleValue ?? 60, 1), 600)
            let answer = await ask(source: source, key: key, content: content, timeout: timeout)
            return Self.reply(["action": answer ?? NSNull()])
        case "hook":
            guard ["claude-code", "codex"].contains(source.key), let payload = message["payload"] as? [String: Any] else { return "" }
            let result = await claude.handle(payload, source: source)
            return source.key == "codex" ? "{}" : result
        default:
            return Self.reply(error: "unknown op \(op)")
        }
    }

    private func browserActivity(op: String, source: IslandSource, message: [String: Any]) -> String {
        let isMeet = source.key == "google-meet"
        let key = IslandContent.key(from: message)
        let pattern = isMeet ? "^meet-[0-9]+-[0-9]+$" : "^run-[0-9]+$"
        guard (isMeet || source.key == "github-actions"),
              key.range(of: pattern, options: .regularExpression) != nil else {
            return Self.reply(error: "Invalid browser activity")
        }
        let leaseKey = "\(source.id.uuidString)/\(key)"
        let island = IslandService.shared
        if op == "browserEnd" {
            browserLeases.removeValue(forKey: leaseKey)?.cancel()
            island.end(appID: source.id, key: key)
            return Self.reply()
        }
        guard let url = Self.browserURL(message["url"] as? String, source: source.key, activityKey: key),
              var content = try? IslandContent(params: message) else {
            return Self.reply(error: "Invalid browser activity")
        }
        content.browserURL = url
        content.alarm = false
        content.actions = [.init(id: "open-browser-activity", title: isMeet ? "Open Meet" : "Open Run",
                                 icon: "arrow.up.right.square")]
        browserLeases.removeValue(forKey: leaseKey)?.cancel()
        island.update(appID: source.id, key: key, content: content)
        // Expire a live row if Chrome closes or loses the tab without sending a final update.
        if content.level == .live {
            let timeout: UInt64 = isMeet ? 75_000_000_000 : 900_000_000_000
            browserLeases[leaseKey] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeout)
                guard !Task.isCancelled else { return }
                self?.browserLeases[leaseKey] = nil
                island.end(appID: source.id, key: key, announceStop: false)
            }
        }
        return Self.reply()
    }

    nonisolated static func browserURL(_ value: String?, source: String, activityKey: String) -> URL? {
        guard let value, let components = URLComponents(string: value), components.scheme == "https",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil else { return nil }
        let pattern: String
        switch (source, components.host) {
        case ("google-meet", "meet.google.com"): pattern = "^/[a-z]{3}-[a-z]{4}-[a-z]{3}$"
        case ("github-actions", "github.com"): pattern = "^/[A-Za-z0-9-]+/[A-Za-z0-9_.-]+/actions/runs/[0-9]+$"
        default: return nil
        }
        guard components.percentEncodedPath.range(of: pattern, options: .regularExpression) != nil else { return nil }
        if source == "github-actions", !components.path.hasSuffix("/" + activityKey.dropFirst(4)) { return nil }
        return components.url
    }

    /// Shows a process that waits for a button and returns the button's id; nil after `timeout` or a dismiss.
    func ask(source: IslandSource, key: String, content: IslandContent, timeout: Double,
             matchesTool: (([String: Any]) -> Bool)? = nil) async -> String? {
        var waiting = content
        waiting.level = .attention
        let id = "\(source.id.uuidString)/\(key)"
        IslandService.shared.update(appID: source.id, key: key, content: waiting)
        return await withCheckedContinuation { continuation in
            let waiter = Waiter(continuation: continuation, matchesTool: matchesTool)
            let token = waiter.token
            waiters[id]?.continuation.resume(returning: nil)
            waiters[id] = waiter
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, self.waiters[id]?.token == token else { return }
                self.finish(source: source.id, key: key, answer: nil)
            }
        }
    }

    func cancelAsk(source: UUID, key: String, toolResult: [String: Any]? = nil) {
        if let toolResult, waiters["\(source.uuidString)/\(key)"]?.matchesTool?(toolResult) != true { return }
        finish(source: source, key: key, answer: nil, announceStop: false)
    }

    private func finish(source: UUID, key: String, answer: String?, announceStop: Bool = true) {
        guard let waiter = waiters.removeValue(forKey: "\(source.uuidString)/\(key)") else { return }
        IslandService.shared.end(appID: source, key: key, announceStop: announceStop)
        waiter.continuation.resume(returning: answer)
    }

    /// A button (or the close button, `nil`) on a process of an outside source.
    func action(_ actionID: String?, source sourceID: UUID, key: String) {
        if key == Self.permissionKey, let entry = pending.values.first(where: { $0.source.id == sourceID }) {
            decide(entry.source, allowed: actionID == "allow", replay: entry.queued)
            return
        }
        finish(source: sourceID, key: key, answer: actionID)
    }

    // MARK: Permission

    /// The source when the user allowed it. A new one is asked about, and its messages wait for the answer.
    private func admit(key: String, message: [String: Any]) -> IslandSource? {
        if let known = sources.first(where: { $0.key == key }) { return known.allowed ? known : nil }
        if var entry = pending[key] {
            entry.queued = Array((entry.queued + [message]).suffix(5))
            pending[key] = entry
            return nil
        }
        let preset = Self.presets[key]
        let name = (message["name"] as? String).map { String($0.prefix(40)) } ?? preset?.name ?? key
        let icon = (message["icon"] as? String).map { String($0.prefix(60)) } ?? preset?.icon ?? "app.connected.to.app.below.fill"
        let source = IslandSource(id: UUID(), key: key, name: name, icon: icon, allowed: false)
        pending[key] = (source, [message])
        let question = IslandContent(icon: icon, title: "\(name) wants to show in the island",
                                     subtitle: "Its processes and questions would appear here", tint: "#FFFFFF",
                                     actions: [.init(id: "allow", title: "Allow", icon: "checkmark"), .init(id: "deny", title: "Don't allow", icon: "xmark")])
        var asking = question
        asking.level = .attention
        IslandService.shared.update(appID: source.id, key: Self.permissionKey, content: asking)
        return nil
    }

    /// Keeps the answer; an allowed source gets what it sent while it waited.
    private func decide(_ source: IslandSource, allowed: Bool, replay: [[String: Any]]) {
        pending[source.key] = nil
        IslandService.shared.end(appID: source.id, key: Self.permissionKey)
        setAllowed(source, allowed)
        guard allowed else { return }
        // Only status updates are worth replaying; a question that waited has had its answer (none) by now.
        for message in replay where (message["op"] as? String ?? "update") != "ask" {
            Task { _ = await handle(message) }
        }
    }

    /// Allows a source without asking (the user connected it from Orc): a known one is switched on, a waiting one gets
    /// its answer, a new one is added.
    func allow(key: String) {
        if let entry = pending[key] { decide(entry.source, allowed: true, replay: entry.queued); return }
        if let known = sources.first(where: { $0.key == key }) { if !known.allowed { setAllowed(known, true) }; return }
        let preset = Self.presets[key]
        setAllowed(IslandSource(id: UUID(), key: key, name: preset?.name ?? key, icon: preset?.icon ?? "app.connected.to.app.below.fill", allowed: true), true)
    }

    func setAllowed(_ source: IslandSource, _ allowed: Bool) {
        let store = AppStore.shared
        var updated = store.settings
        var list = updated.islandSources ?? []
        var entry = source
        entry.allowed = allowed
        if let index = list.firstIndex(where: { $0.key == source.key }) { list[index] = entry } else { list.append(entry) }
        updated.islandSources = list
        store.settings = updated
        if !allowed {
            let prefix = source.id.uuidString + "/"
            for key in Array(browserLeases.keys) where key.hasPrefix(prefix) {
                browserLeases.removeValue(forKey: key)?.cancel()
            }
            IslandService.shared.end(appID: source.id)
        }
    }

    static let presets: [String: (name: String, icon: String)] = [
        "claude-code": ("Claude Code", "sparkle"),
        "codex": ("Codex", "chevron.left.forwardslash.chevron.right"),
        "google-meet": ("Google Meet", "video.fill"),
        "github-actions": ("GitHub Actions", "arrow.triangle.branch"),
        ShellIntegration.sourceKey: ("Terminal", "terminal"),
    ]

    static func validKey(_ key: String) -> String? {
        key.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil ? key : nil
    }

    nonisolated static func reply(_ fields: [String: Any] = [:], error: String? = nil) -> String {
        var object = fields
        object["ok"] = error == nil
        if let error { object["error"] = error }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// `orc-island`: a small shell command, so hooks and scripts need nothing installed. It stays silent and succeeds when
    /// Orc is not running, so a hook never fails because of the island.
    static let commandScript = #"""
    #!/bin/bash
    # orc-island: show processes in the Orc island (written by Orc; it is replaced on every start).
    #   orc-island hook <source> < hook-input.json   forward an agent hook event (Claude Code: source claude-code)
    #   orc-island send '<json>'                     send one message, see IslandIngress.swift for the fields
    SOCK="$HOME/Library/Application Support/OrcPM/island.sock"
    [ -S "$SOCK" ] || exit 0
    case "$1" in
      hook)
        src="${2:-claude-code}"
        case "$src" in *[!a-z0-9-]*|'') exit 0 ;; esac
        payload="$(cat)"
        [ -n "$payload" ] || exit 0
        printf '{"op":"hook","source":"%s","payload":%s}\n' "$src" "$payload" | nc -U "$SOCK" 2>/dev/null
        exit 0 ;;
      send)
        [ -n "$2" ] || exit 2
        printf '%s\n' "$2" | nc -U "$SOCK" ;;
      *)
        echo "usage: orc-island hook <source> < input.json | orc-island send '<json>'" >&2
        exit 2 ;;
    esac
    """#
}

/// The Unix socket behind `IslandIngress`: accepts a connection, reads one line of JSON, hands it over, writes the reply
/// line and closes. Only the user can connect (mode 0600 in the user's own folder).
final class IslandSocketServer: @unchecked Sendable {
    private let path: String
    private let handler: @Sendable ([String: Any]) async -> String
    private let queue = DispatchQueue(label: "orc.island.socket", attributes: .concurrent)
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    /// A message larger than this (an agent's hook with a whole file in it) is cut off and dropped.
    private static let maxMessage = 8 * 1024 * 1024

    init(path: String, handler: @escaping @Sendable ([String: Any]) async -> String) {
        self.path = path
        self.handler = handler
    }

    func start() throws {
        unlink(path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            path.withCString { name in _ = strncpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), name, capacity - 1) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { close(listener); throw POSIXError(.init(rawValue: errno) ?? .EADDRINUSE) }
        chmod(path, 0o600)
        guard listen(listener, 16) == 0 else { close(listener); throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.resume()
        self.source = source
    }

    private func acceptOne() {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        queue.async { [weak self] in self?.serve(client) }
    }

    private func serve(_ client: Int32) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while data.count < Self.maxMessage {
            let count = read(client, &buffer, buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
            if buffer[count - 1] == UInt8(ascii: "\n") { break }
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            respond(client, IslandIngress.reply(error: "send one JSON object on one line"))
            return
        }
        let handler = handler
        Task {
            let reply = await handler(object)
            self.respond(client, reply)
        }
    }

    private func respond(_ client: Int32, _ reply: String) {
        queue.async {
            let bytes = Array((reply.isEmpty ? reply : reply + "\n").utf8)
            var offset = 0
            while offset < bytes.count {
                let written = bytes[offset...].withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
                if written <= 0 { break }
                offset += written
            }
            close(client)
        }
    }
}
