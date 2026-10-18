import CryptoKit
import Foundation
import Network

/// LAN server that delivers web mini apps to paired devices. Protocol: docs/delivery.md.
@MainActor
final class DeliveryServer: ObservableObject {
    static let shared = DeliveryServer()
    static let preferredPort: UInt16 = 7419
    /// Backend answers up to this size are read whole; larger or unsized ones are streamed.
    private static let bufferedLimit = 4_000_000

    struct PairedDevice: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var platform: String
        var tokenHash: String
        var pairedAt: Date
        var lastSeen: Date?

        var target: DeliveryTarget { DeliveryTarget(rawValue: platform).flatMap { $0.isRemote ? $0 : nil } ?? .web }
    }

    struct PairingCode: Equatable {
        var code: String
        var expiresAt: Date
    }

    struct LogLine: Identifiable {
        let id = UUID()
        var date: Date
        var device: String
        var app: String
        var level: String
        var text: String
    }

    private struct Persisted: Codable {
        var enabled: Bool
        var devices: [PairedDevice]
    }

    private final class Socket {
        let connection: NWConnection
        var buffer = Data()
        var deviceID: String?
        var cookieDeviceID: String?
        var openedApp: UUID?
        init(connection: NWConnection) { self.connection = connection }
    }

    @Published private(set) var isEnabled = false
    @Published private(set) var port: UInt16?
    @Published private(set) var addresses: [String] = []
    @Published private(set) var status: String?
    @Published private(set) var devices: [PairedDevice] = []
    @Published private(set) var pairing: PairingCode?
    @Published private(set) var logs: [LogLine] = []
    /// Device id to the app it has in front (nil = connected, on the app list).
    @Published private(set) var onlineDevices: [String: UUID?] = [:]

    private var listener: NWListener?
    private var sockets: [ObjectIdentifier: Socket] = [:]
    private var failedPairs: [String: [Date]] = [:]
    private var versions: [UUID: String] = [:]
    private var appsSignature = ""
    private var timer: Timer?
    private var ticks = 0

    private var store: AppStore { AppStore.shared }

    private var fileURL: URL {
        PersistenceStore().stateURL.deletingLastPathComponent().appendingPathComponent("delivery.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let persisted = try? decoder.decode(Persisted.self, from: data) {
                devices = persisted.devices
                isEnabled = persisted.enabled
            }
        }
    }

    /// Called once at launch; the server stays off unless the user turned it on.
    func startIfEnabled() {
        if isEnabled { start() }
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        save()
        enabled ? start() : stop()
    }

    // MARK: Pairing

    func startPairing() {
        pairing = PairingCode(code: String(format: "%06d", Int.random(in: 0..<1_000_000)),
                              expiresAt: Date().addingTimeInterval(120))
    }

    var pairingURL: String? {
        guard let pairing, let port, let host = addresses.first else { return nil }
        return "http://\(host):\(port)/pair?code=\(pairing.code)"
    }

    func revoke(_ device: PairedDevice) {
        devices.removeAll { $0.id == device.id }
        save()
        for socket in sockets.values where socket.deviceID == device.id {
            send(["type": "revoked"], to: socket, thenClose: true)
        }
        onlineDevices[device.id] = nil
    }

    func open(_ app: MiniAppDefinition, on device: PairedDevice) {
        for socket in sockets.values where socket.deviceID == device.id {
            send(["type": "open", "appId": app.id.uuidString], to: socket)
        }
    }

    func clearLogs() { logs.removeAll() }

    func deliverableApps(for target: DeliveryTarget) -> [MiniAppDefinition] {
        store.allMiniApps.filter {
            $0.runtimeFolderPath != nil && ($0.runtimeWebManifest?.targets.contains(target) ?? false)
        }
    }

    // MARK: Listener

    private func start(port requested: UInt16? = DeliveryServer.preferredPort) {
        stop()
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try requested.flatMap(NWEndpoint.Port.init(rawValue:)).map { try NWListener(using: parameters, on: $0) }
                ?? NWListener(using: parameters)
            listener.service = NWListener.Service(name: Host.current().localizedName ?? "Orc", type: "_orc._tcp",
                                                  txtRecord: NWTXTRecord(["v": "1"]))
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.listenerChanged(state, requested: requested) }
            }
            listener.start(queue: .main)
            self.listener = listener
            status = "Starting…"
        } catch {
            if requested != nil { start(port: nil) } else { status = "Could not start: \(error.localizedDescription)" }
        }
    }

    private func listenerChanged(_ state: NWListener.State, requested: UInt16?) {
        switch state {
        case .ready:
            port = listener?.port?.rawValue
            addresses = DeliveryNetwork.lanAddresses()
            status = addresses.isEmpty ? "No local network connection" : nil
            startTimer()
            AppLog.info("Delivery server listening on port \(port ?? 0)")
        case let .failed(error):
            AppLog.error("Delivery server failed: \(error.localizedDescription)")
            if requested != nil { start(port: nil) } else { stop(); status = "Stopped: \(error.localizedDescription)" }
        default:
            break
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        for socket in sockets.values { socket.connection.cancel() }
        sockets.removeAll()
        onlineDevices.removeAll()
        timer?.invalidate()
        timer = nil
        port = nil
        pairing = nil
        status = nil
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(Persisted(enabled: isEnabled, devices: devices)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic])
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let host = connection.endpoint.hostString
        guard DeliveryNetwork.isLocal(host) else {
            AppLog.info("Delivery: refused connection from \(host)")
            connection.cancel()
            return
        }
        connection.start(queue: .main)
        receiveHTTP(connection, buffer: Data(), host: host)
    }

    private func receiveHTTP(_ connection: NWConnection, buffer: Data, host: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                do {
                    if let (request, _) = try DeliveryRequest.parse(buffer, remoteHost: host) {
                        self.handle(request, on: connection)
                    } else if complete || error != nil {
                        connection.cancel()
                    } else {
                        self.receiveHTTP(connection, buffer: buffer, host: host)
                    }
                } catch {
                    self.reply(.error("bad_request", "Malformed request", status: 400), on: connection)
                }
            }
        }
    }

    private func reply(_ response: DeliveryResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func handle(_ request: DeliveryRequest, on connection: NWConnection) {
        if request.path == "/v1/socket" {
            upgrade(request, on: connection)
            return
        }
        Task { @MainActor in
            let response = await self.route(request)
            if let stream = response.stream {
                self.relay(stream, head: response.streamHead(), on: connection)
            } else {
                self.reply(response, on: connection)
            }
        }
    }

    /// Sends a chunked response, one chunk per piece the backend writes, until it ends or the device leaves.
    private func relay(_ stream: AsyncThrowingStream<Data, Error>, head: Data, on connection: NWConnection) {
        let relaying = Task { @MainActor in
            func send(_ data: Data) async -> Bool {
                await withCheckedContinuation { continuation in
                    connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
                }
            }
            var alive = await send(head)
            do {
                for try await chunk in stream where alive && !chunk.isEmpty {
                    let framed = Data(String(chunk.count, radix: 16).utf8) + Data("\r\n".utf8) + chunk + Data("\r\n".utf8)
                    alive = await send(framed)
                    if !alive { break }
                }
                if alive { _ = await send(Data("0\r\n\r\n".utf8)) }
            } catch {
                AppLog.info("Delivery: stream ended with \(error.localizedDescription)")
            }
            connection.cancel()
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: relaying.cancel()
            default: break
            }
        }
    }

    // MARK: Auth

    private static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func device(token: String?) -> PairedDevice? {
        guard let token, !token.isEmpty else { return nil }
        let hash = Self.hash(token)
        return devices.first { $0.tokenHash == hash }
    }

    private func device(for request: DeliveryRequest) -> PairedDevice? {
        if let auth = request.header("authorization"), auth.hasPrefix("Bearer ") {
            return device(token: String(auth.dropFirst(7)))
        }
        return device(token: request.cookies["orc_token"])
    }

    private func touch(_ deviceID: String) {
        guard let index = devices.firstIndex(where: { $0.id == deviceID }) else { return }
        devices[index].lastSeen = Date()
    }

    // MARK: Routes

    private func route(_ request: DeliveryRequest) async -> DeliveryResponse {
        switch (request.method, request.path) {
        case ("GET", "/pair"):
            return .html(DeliveryPages.pair)
        case ("POST", "/v1/pair"):
            return pair(request)
        case ("GET", "/orc-bridge.js"):
            return bridgeScript(request)
        default:
            break
        }
        guard let device = device(for: request) else {
            let wantsPage = request.method == "GET" && (request.header("accept") ?? "").contains("text/html")
            return wantsPage ? .redirect("/pair") : .error("unauthorized", "Pair this device in Orc first", status: 401)
        }
        touch(device.id)
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch (request.method, parts.first ?? "") {
        case ("GET", ""):
            return .html(DeliveryPages.home(macName: Host.current().localizedName ?? "Mac"))
        case ("GET", "v1") where parts == ["v1", "apps"]:
            return .json(["apps": appList(for: device.target)])
        case ("GET", "v1") where parts.count == 4 && parts[1] == "apps" && parts[3] == "manifest":
            guard let app = app(parts[2], for: device),
                  let data = try? JSONEncoder().encode(app.runtimeWebManifest) else {
                return .error("not_found", "No such app", status: 404)
            }
            return DeliveryResponse(status: 200, headers: ["Content-Type": "application/json"], body: data)
        case (_, "apps") where parts.count >= 2:
            guard let app = app(parts[1], for: device) else { return .error("not_found", "No such app", status: 404) }
            if parts.count == 2 && !request.path.hasSuffix("/") { return .redirect("/apps/\(parts[1])/") }
            let rest = parts.dropFirst(2).joined(separator: "/")
            if parts.count >= 3 && parts[2] == "backend" {
                return await proxy(app, path: "/" + parts.dropFirst(3).joined(separator: "/"), request: request, injectBridge: false)
            }
            var response = await serve(app, subpath: rest, request: request)
            // Backends may send `Referrer-Policy: no-referrer`; the cookie lets `fetch('/api/x')` still find its app.
            if response.headers["Set-Cookie"] == nil, (response.headers["Content-Type"] ?? "").contains("text/html") {
                response.headers["Set-Cookie"] = "orc_app=\(app.id.uuidString); Path=/; SameSite=Strict"
            }
            return response
        default:
            // Pages that use absolute paths (fetch('/api/x'), <img src="/logo.png">) land here.
            // Send them to the app the page was loaded from.
            var candidates: [String] = []
            if let referer = request.header("referer"), let range = referer.range(of: "/apps/") {
                candidates.append(String(referer[range.upperBound...].prefix { $0 != "/" }))
            }
            if let remembered = request.cookies["orc_app"] { candidates.append(remembered) }
            for id in candidates {
                if let app = app(id, for: device) {
                    return await serve(app, subpath: String(request.path.dropFirst()), request: request)
                }
            }
            return .error("not_found", "Not found", status: 404)
        }
    }

    private func pair(_ request: DeliveryRequest) -> DeliveryResponse {
        let now = Date()
        let recent = (failedPairs[request.remoteHost] ?? []).filter { now.timeIntervalSince($0) < 60 }
        failedPairs[request.remoteHost] = recent
        guard recent.count < 5 else { return .error("rate_limited", "Too many attempts, wait a minute", status: 429) }
        let body = request.jsonBody
        guard let pairing, pairing.expiresAt > now, let code = body["code"] as? String, code == pairing.code else {
            failedPairs[request.remoteHost, default: []].append(now)
            return .error("invalid_code", "The code is wrong or expired. Start pairing again in Orc.", status: 403)
        }
        self.pairing = nil
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let platform = (body["platform"] as? String).flatMap(DeliveryTarget.init(rawValue:)).flatMap { $0.isRemote ? $0 : nil } ?? .web
        let name = (body["deviceName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)
        let device = PairedDevice(id: UUID().uuidString, name: name.map(String.init).flatMap { $0.isEmpty ? nil : $0 } ?? "Device",
                                  platform: platform.rawValue, tokenHash: Self.hash(token), pairedAt: now, lastSeen: now)
        devices.append(device)
        save()
        AppLog.info("Delivery: paired \(device.name) (\(device.platform)) from \(request.remoteHost)")
        var response = DeliveryResponse.json(["deviceId": device.id, "token": token])
        response.headers["Set-Cookie"] = "orc_token=\(token); Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict"
        return response
    }

    private func app(_ id: String, for device: PairedDevice) -> MiniAppDefinition? {
        deliverableApps(for: device.target).first { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }
    }

    private func appList(for target: DeliveryTarget) -> [[String: Any]] {
        deliverableApps(for: target).map { app in
            [
                "id": app.id.uuidString,
                "name": app.name,
                "icon": app.icon,
                "details": app.details,
                "version": versions[app.id] ?? store.deliveryVersion(for: app),
                "unavailable": app.runtimeWebManifest?.unavailablePermissions(on: target).map(\.rawValue) ?? [],
            ]
        }
    }

    private func serve(_ app: MiniAppDefinition, subpath: String, request: DeliveryRequest) async -> DeliveryResponse {
        guard let manifest = app.runtimeWebManifest, let folderPath = app.runtimeFolderPath else {
            return .error("not_found", "No such app", status: 404)
        }
        if manifest.backend?.servesUI == true {
            return await proxy(app, path: "/" + subpath, request: request, injectBridge: true)
        }
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true).resolvingSymlinksInPath()
        let relative = subpath.isEmpty ? manifest.entry : subpath
        let file = folder.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(folder.path + "/"), relative.split(separator: "/").allSatisfy({ !$0.hasPrefix(".") }) else {
            return .error("forbidden", "Outside the app folder", status: 403)
        }
        let version = store.deliveryVersion(for: app)
        if request.header("if-none-match") == "\"\(version)\"" { return DeliveryResponse(status: 304) }
        guard let data = try? Data(contentsOf: file) else { return .error("not_found", "Not found", status: 404) }
        let type = DeliveryResponse.contentType(for: file)
        let body = type.hasPrefix("text/html") ? Self.injectBridge(into: data, appID: app.id) : data
        return DeliveryResponse(status: 200, headers: ["Content-Type": type, "ETag": "\"\(version)\""], body: body)
    }

    private func proxy(_ app: MiniAppDefinition, path: String, request: DeliveryRequest, injectBridge: Bool) async -> DeliveryResponse {
        do {
            let port = try await MiniAppBackendService.shared.ensureRunning(app, dataDirectory: store.backendDataDirectory(for: app))
            let query = request.rawQuery.map { "?" + $0 } ?? ""
            guard let url = URL(string: "http://127.0.0.1:\(port)\(path)\(query)") else {
                return .error("bad_request", "Invalid path", status: 400)
            }
            var forward = URLRequest(url: url)
            forward.httpMethod = request.method
            forward.timeoutInterval = 120
            // The backend only trusts its own origin, so a phone's origin is rewritten and its referer dropped.
            let skipped: Set<String> = ["host", "cookie", "authorization", "connection", "content-length", "accept-encoding", "upgrade", "origin", "referer"]
            for (key, value) in request.headers where !skipped.contains(key) { forward.setValue(value, forHTTPHeaderField: key) }
            if request.header("origin") != nil { forward.setValue("http://127.0.0.1:\(port)", forHTTPHeaderField: "Origin") }
            if !request.body.isEmpty { forward.httpBody = request.body }
            let (http, chunks) = try await DeliveryUpstream.open(forward)
            var headers: [String: String] = [:]
            let dropped: Set<String> = ["content-length", "transfer-encoding", "connection", "content-encoding", "keep-alive"]
            for (key, value) in http.allHeaderFields {
                let name = String(describing: key)
                if !dropped.contains(name.lowercased()) { headers[name] = String(describing: value) }
            }
            let isHTML = (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("text/html")
            // Pages and small answers are read whole (the bridge is injected into pages). Everything else, such as an
            // endless audio feed or a big file, is relayed chunk by chunk.
            let length = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init)
            let bodyless = request.method == "HEAD" || [204, 304].contains(http.statusCode)
            if !isHTML && !bodyless && (length ?? .max) > Self.bufferedLimit {
                return DeliveryResponse(status: http.statusCode, headers: headers, stream: chunks)
            }
            var data = Data()
            for try await chunk in chunks { data.append(chunk) }
            let body = injectBridge && isHTML ? Self.injectBridge(into: data, appID: app.id) : data
            return DeliveryResponse(status: http.statusCode, headers: headers, body: body)
        } catch {
            return .error("backend_unavailable", error.localizedDescription, status: 502)
        }
    }

    private static func injectBridge(into data: Data, appID: UUID) -> Data {
        guard var html = String(data: data, encoding: .utf8) else { return data }
        let tag = "<script src=\"/orc-bridge.js?app=\(appID.uuidString)\"></script>"
        // After <head>, else after <html>, else after the doctype, so the page never drops into quirks mode.
        let anchors = ["<head(\\s[^>]*)?>", "<html(\\s[^>]*)?>", "<!doctype[^>]*>"]
        if let anchor = anchors.lazy.compactMap({ html.range(of: $0, options: [.regularExpression, .caseInsensitive]) }).first {
            html.insert(contentsOf: tag, at: anchor.upperBound)
        } else {
            html = tag + html
        }
        return Data(html.utf8)
    }

    private func bridgeScript(_ request: DeliveryRequest) -> DeliveryResponse {
        var appID = "null"
        var permissions = "[]"
        if let device = device(for: request), let id = request.query["app"], let app = app(id, for: device) {
            appID = "\"\(app.id.uuidString)\""
            let names = app.runtimeWebManifest?.permissions.map(\.rawValue) ?? []
            permissions = String(data: (try? JSONSerialization.data(withJSONObject: names)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        }
        let script = DeliveryPages.bridge
            .replacingOccurrences(of: "__APP__", with: appID)
            .replacingOccurrences(of: "__PERMISSIONS__", with: permissions)
        return DeliveryResponse(status: 200, headers: ["Content-Type": "text/javascript; charset=utf-8"], body: Data(script.utf8))
    }

    // MARK: WebSocket

    private func upgrade(_ request: DeliveryRequest, on connection: NWConnection) {
        guard let handshake = DeliveryWebSocket.handshake(for: request) else {
            reply(.error("bad_request", "Expected a WebSocket upgrade", status: 400), on: connection)
            return
        }
        let socket = Socket(connection: connection)
        socket.cookieDeviceID = device(for: request)?.id
        let key = ObjectIdentifier(socket)
        sockets[key] = socket
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .cancelled, .failed: self?.dropSocket(key)
                default: break
                }
            }
        }
        connection.send(content: handshake, completion: .contentProcessed { _ in })
        receiveFrames(socket)
    }

    private func dropSocket(_ key: ObjectIdentifier) {
        guard let socket = sockets.removeValue(forKey: key) else { return }
        if let id = socket.deviceID, !sockets.values.contains(where: { $0.deviceID == id }) {
            onlineDevices[id] = nil
        }
    }

    private func receiveFrames(_ socket: Socket) {
        socket.connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data { socket.buffer.append(data) }
                do {
                    while let (frame, consumed) = try DeliveryWebSocket.parse(socket.buffer) {
                        socket.buffer.removeFirst(consumed)
                        switch frame {
                        case let .text(text): self.handleMessage(text, from: socket)
                        case let .ping(payload): socket.connection.send(content: DeliveryWebSocket.frame(opcode: 0xA, payload: payload), completion: .contentProcessed { _ in })
                        case .close: socket.connection.cancel(); return
                        case nil: break
                        }
                    }
                } catch {
                    socket.connection.cancel()
                    return
                }
                if complete || error != nil { socket.connection.cancel() } else { self.receiveFrames(socket) }
            }
        }
    }

    private func send(_ message: [String: Any], to socket: Socket, thenClose: Bool = false) {
        let safe = Self.jsonSafe(message)
        guard JSONSerialization.isValidJSONObject(safe), let data = try? JSONSerialization.data(withJSONObject: safe) else { return }
        let connection = socket.connection
        connection.send(content: DeliveryWebSocket.frame(opcode: 0x1, payload: data), completion: .contentProcessed { _ in
            if thenClose { connection.cancel() }
        })
    }

    private func handleMessage(_ text: String, from socket: Socket) {
        guard let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = message["type"] as? String else { return }
        if type == "hello" {
            guard let device = device(token: message["token"] as? String) ?? devices.first(where: { $0.id == socket.cookieDeviceID }) else {
                send(["type": "error", "code": "unauthorized"], to: socket, thenClose: true)
                return
            }
            guard (message["protocol"] as? Int ?? 1) == 1 else {
                send(["type": "error", "code": "protocol_mismatch"], to: socket, thenClose: true)
                return
            }
            socket.deviceID = device.id
            touch(device.id)
            onlineDevices[device.id] = .some(nil)
            send(["type": "welcome", "macName": Host.current().localizedName ?? "Mac", "protocol": 1], to: socket)
            send(["type": "apps.changed", "apps": appList(for: device.target)], to: socket)
            return
        }
        guard let deviceID = socket.deviceID, let device = devices.first(where: { $0.id == deviceID }) else {
            send(["type": "error", "code": "unauthorized"], to: socket)
            return
        }
        touch(deviceID)
        switch type {
        case "ping":
            send(["type": "pong"], to: socket)
        case "opened":
            let app = (message["appId"] as? String).flatMap { app($0, for: device) }
            socket.openedApp = app?.id
            onlineDevices[deviceID] = .some(app?.id)
            if let app { versions[app.id] = store.deliveryVersion(for: app) }
        case "log":
            let args = (message["args"] as? [Any] ?? []).map { "\($0)" }.joined(separator: " ")
            let appName = (message["appId"] as? String).flatMap { app($0, for: device) }?.name ?? "—"
            appendLog(device: device.name, app: appName, level: message["level"] as? String ?? "log", text: args)
        case "bridge.call":
            let id = message["id"] ?? NSNull()
            guard let method = message["method"] as? String,
                  let app = (message["appId"] as? String).flatMap({ app($0, for: device) }) else {
                send(["type": "bridge.result", "id": id, "ok": false, "error": ["code": "permission_denied", "message": "Unknown app"]], to: socket)
                return
            }
            let params = message["params"] as? [String: Any] ?? [:]
            appendLog(device: device.name, app: app.name, level: "bridge", text: method)
            Task { @MainActor in
                do {
                    let result = try await RuntimeBridgeDispatcher.relayedCall(method: method, params: params, miniApp: app,
                                                                               target: device.target, store: self.store)
                    self.send(["type": "bridge.result", "id": id, "ok": true, "result": result], to: socket)
                } catch let error as RuntimeBridgeDispatcher.BridgeError {
                    self.send(["type": "bridge.result", "id": id, "ok": false, "error": ["code": error.code, "message": error.message]], to: socket)
                } catch RuntimeWebBridgeError.permissionDenied(let permission) {
                    self.send(["type": "bridge.result", "id": id, "ok": false, "error": ["code": "permission_denied", "message": "\(app.name) does not have the \(permission) permission"]], to: socket)
                } catch {
                    self.send(["type": "bridge.result", "id": id, "ok": false, "error": ["code": "failed", "message": error.localizedDescription]], to: socket)
                }
            }
        default:
            break
        }
    }

    private func appendLog(device: String, app: String, level: String, text: String) {
        logs.append(LogLine(date: Date(), device: device, app: app, level: level, text: String(text.prefix(2000))))
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }

    /// Bridge results come from native code; make sure only JSON types reach the wire.
    private static func jsonSafe(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]: return dictionary.mapValues(jsonSafe)
        case let array as [Any]: return array.map(jsonSafe)
        case let date as Date: return ISO8601DateFormatter().string(from: date)
        case let data as Data: return data.base64EncodedString()
        case let uuid as UUID: return uuid.uuidString
        case let url as URL: return url.absoluteString
        case is String, is NSNumber, is NSNull: return value
        default: return String(describing: value)
        }
    }

    // MARK: Hot reload

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        ticks += 1
        if let pairing, pairing.expiresAt < Date() { self.pairing = nil }
        let opened = Set(sockets.values.compactMap(\.openedApp))
        for appID in opened {
            guard let app = store.allMiniApps.first(where: { $0.id == appID }) else { continue }
            let version = store.deliveryVersion(for: app)
            if let previous = versions[appID], previous != version {
                for socket in sockets.values where socket.openedApp == appID {
                    send(["type": "reload", "appId": appID.uuidString, "version": version], to: socket)
                }
                appendLog(device: "Orc", app: app.name, level: "reload", text: "Files changed, reloading devices")
            }
            versions[appID] = version
        }
        guard ticks % 3 == 0 else { return }
        let signature = DeliveryTarget.allCases.filter(\.isRemote)
            .map { target in deliverableApps(for: target).map { "\($0.id)\($0.name)\($0.icon)" }.joined() }
            .joined(separator: "|")
        if signature != appsSignature {
            if !appsSignature.isEmpty {
                for socket in sockets.values {
                    guard let id = socket.deviceID, let device = devices.first(where: { $0.id == id }) else { continue }
                    send(["type": "apps.changed", "apps": appList(for: device.target)], to: socket)
                }
            }
            appsSignature = signature
        }
        let current = DeliveryNetwork.lanAddresses()
        if current != addresses { addresses = current }
    }
}
