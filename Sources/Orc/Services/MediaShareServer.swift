import Foundation
import ImageIO
import Network
import Security
import UniformTypeIdentifiers

/// Bookkeeping for short-lived public links to single media library files (`orc.media.publicUrl`). Pure, so it is
/// tested without the network. See docs/connectors.md, "Public media links".
struct MediaShareRegistry {
    struct Share: Equatable {
        let token: String
        /// The app that opened the link; only it can close it.
        let owner: String
        let mediaID: String
        let file: URL
        let mime: String
        let expiresAt: Date
        /// A JPEG copy Orc made for Instagram; deleted when the link closes.
        let temporary: Bool
    }

    struct Refused: Error, Equatable { let message: String }

    /// Long enough for Instagram to fetch and process a video, short enough that a leaked link soon stops working.
    static let lifetime: TimeInterval = 30 * 60
    /// A carousel has at most 10 items.
    static let maxPerApp = 10

    private(set) var shares: [String: Share] = [:]

    var isEmpty: Bool { shares.isEmpty }

    mutating func add(_ share: Share) throws {
        guard shares.values.filter({ $0.owner == share.owner }).count < Self.maxPerApp else {
            throw Refused(message: "At most \(Self.maxPerApp) public links per app at a time; close the old ones first")
        }
        shares[share.token] = share
    }

    /// The live share for a token, or nil when it is unknown or expired.
    func share(for token: String, now: Date) -> Share? {
        guard let share = shares[token], share.expiresAt > now else { return nil }
        return share
    }

    mutating func removeExpired(now: Date) -> [Share] {
        remove { $0.expiresAt <= now }
    }

    mutating func remove(owner: String, mediaID: String? = nil) -> [Share] {
        remove { $0.owner == owner && (mediaID == nil || $0.mediaID == mediaID) }
    }

    mutating func removeAll() -> [Share] {
        remove { _ in true }
    }

    private mutating func remove(where match: (Share) -> Bool) -> [Share] {
        let gone = shares.values.filter(match)
        for share in gone { shares[share.token] = nil }
        return gone
    }

    /// 32 random bytes, base64url: 43 characters nobody can guess.
    static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// `GET /m/<token>/<file> HTTP/1.1` → (GET, token). Any other shape is nil (answered with 404).
    static func route(_ requestLine: String) -> (method: String, token: String)? {
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        let path = parts[1].split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 4, path[0].isEmpty, path[1] == "m",
              path[2].range(of: "^[A-Za-z0-9_-]{32,64}$", options: .regularExpression) != nil,
              path[3].range(of: "^media\\.(jpg|mp4|mov)$", options: .regularExpression) != nil else { return nil }
        return (String(parts[0]), String(path[2]))
    }

    /// The tunnel address the user typed: https only, no query, no login, no trailing slash.
    static func cleanBase(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URLComponents(string: text), url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !text.contains(where: { $0.isWhitespace }) else { return nil }
        return text
    }

    static func publicURL(base: String, token: String, fileExtension: String) -> String {
        "\(base)/m/\(token)/media.\(fileExtension)"
    }
}

/// A read-only HTTP server on 127.0.0.1 that serves only the files behind live share tokens. It listens only while
/// at least one link is open and stops when the last one closes or expires. The user points a tunnel (such as
/// `cloudflared tunnel --url http://127.0.0.1:47821`) at it and enters the tunnel's https address in Settings →
/// Connectors → Instagram, because the Instagram Graph API fetches media only from public URLs.
final class MediaShareServer: @unchecked Sendable {
    static let shared = MediaShareServer()
    static let port: UInt16 = 47821

    struct ShareError: LocalizedError {
        let code: String
        let message: String
        var errorDescription: String? { message }
    }

    private let queue = DispatchQueue(label: "orc.media-share")
    private var registry = MediaShareRegistry()
    private var listener: NWListener?
    private var listenerState: NWListener.State?
    private var sweep: DispatchSourceTimer?

    private static var copiesFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("OrcMediaShare", isDirectory: true)
    }

    /// Opens a link to one file and returns its public address. Images that are not JPEG are converted (Instagram
    /// accepts only JPEG); video must be MP4 or MOV.
    func open(owner: String, mediaID: String, kind: String, mime: String, file: URL, base: String) async throws -> (url: String, expiresAt: Date) {
        let token = MediaShareRegistry.newToken()
        let (served, servedMime, ext, temporary) = try await Task.detached(priority: .userInitiated) {
            try Self.prepare(kind: kind, mime: mime, file: file, token: token)
        }.value
        let expiresAt = Date().addingTimeInterval(MediaShareRegistry.lifetime)
        let share = MediaShareRegistry.Share(token: token, owner: owner, mediaID: mediaID, file: served, mime: servedMime,
                                             expiresAt: expiresAt, temporary: temporary)
        do {
            try queue.sync {
                try registry.add(share)
                startIfNeeded()
            }
        } catch let refused as MediaShareRegistry.Refused {
            if temporary { try? FileManager.default.removeItem(at: served) }
            throw ShareError(code: "rate_limited", message: refused.message)
        }
        try await waitUntilListening()
        AppLog.info("Opened a public link for media \(mediaID) until \(expiresAt)", source: "connectors")
        return (MediaShareRegistry.publicURL(base: base, token: token, fileExtension: ext), expiresAt)
    }

    /// Closes the app's links (one file or all of them). Returns how many closed.
    @discardableResult
    func close(owner: String, mediaID: String? = nil) -> Int {
        queue.sync {
            let gone = registry.remove(owner: owner, mediaID: mediaID)
            cleanUp(gone)
            return gone.count
        }
    }

    // MARK: Files

    private static func prepare(kind: String, mime: String, file: URL, token: String) throws -> (URL, String, String, Bool) {
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw ShareError(code: "missing_file", message: "The file is missing from the library folder.")
        }
        switch kind {
        case "video":
            switch mime {
            case "video/mp4": return (file, mime, "mp4", false)
            case "video/quicktime": return (file, mime, "mov", false)
            default: throw ShareError(code: "unsupported", message: "Instagram accepts MP4 or MOV video only.")
            }
        case "image":
            if mime == "image/jpeg" { return (file, mime, "jpg", false) }
            let copy = try jpegCopy(of: file, token: token)
            return (copy, "image/jpeg", "jpg", true)
        default:
            throw ShareError(code: "unsupported", message: "Only images and videos can get a public link.")
        }
    }

    /// Instagram takes JPEG only: PNG, HEIC and WebP are re-encoded once into a private temporary copy.
    private static func jpegCopy(of file: URL, token: String) throws -> URL {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2160]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ShareError(code: "unsupported", message: "Orc could not read this image to convert it to JPEG.")
        }
        let folder = copiesFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = folder.appendingPathComponent("\(token).jpg")
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ShareError(code: "unsupported", message: "Orc could not write a JPEG copy.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ShareError(code: "unsupported", message: "Orc could not write a JPEG copy.")
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        return target
    }

    // MARK: Listener (all on `queue`)

    private func startIfNeeded() {
        if listener == nil {
            do {
                let parameters = NWParameters.tcp
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
                parameters.allowLocalEndpointReuse = true
                let listener = try NWListener(using: parameters)
                listener.stateUpdateHandler = { [weak self] state in self?.listenerState = state }
                listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
                listenerState = .setup
                listener.start(queue: queue)
                self.listener = listener
            } catch {
                listenerState = .failed(.posix(.EADDRINUSE))
            }
        }
        if sweep == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 30, repeating: 30)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                cleanUp(registry.removeExpired(now: Date()))
            }
            timer.resume()
            sweep = timer
        }
    }

    private func waitUntilListening() async throws {
        for _ in 0..<40 {
            switch queue.sync(execute: { listenerState }) {
            case .ready: return
            case .failed, .cancelled:
                queue.sync { stopIfIdle(force: true) }
                throw ShareError(code: "unavailable", message: "Orc could not listen on 127.0.0.1:\(Self.port); another program may use that port.")
            default: try await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        throw ShareError(code: "unavailable", message: "Orc's media link server did not start in time.")
    }

    private func cleanUp(_ gone: [MediaShareRegistry.Share]) {
        for share in gone where share.temporary { try? FileManager.default.removeItem(at: share.file) }
        stopIfIdle(force: false)
    }

    private func stopIfIdle(force: Bool) {
        guard force || registry.isEmpty else { return }
        listener?.cancel()
        listener = nil
        listenerState = nil
        sweep?.cancel()
        sweep = nil
        if force {
            for share in registry.removeAll() where share.temporary { try? FileManager.default.removeItem(at: share.file) }
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHead(connection, buffer: Data())
        queue.asyncAfter(deadline: .now() + 600) { connection.cancel() }
    }

    private func receiveHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
                respond(connection, requestLine: head.components(separatedBy: "\r\n").first ?? "")
            } else if error != nil || done || buffer.count > 16 * 1024 {
                connection.cancel()
            } else {
                receiveHead(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, requestLine: String) {
        guard let (method, token) = MediaShareRegistry.route(requestLine),
              let share = registry.share(for: token, now: Date()) else {
            return finish(connection, status: "404 Not Found")
        }
        guard method == "GET" || method == "HEAD" else { return finish(connection, status: "405 Method Not Allowed") }
        guard let handle = try? FileHandle(forReadingFrom: share.file),
              let size = (try? FileManager.default.attributesOfItem(atPath: share.file.path))?[.size] as? NSNumber else {
            return finish(connection, status: "404 Not Found")
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(share.mime)\r\nContent-Length: \(size.int64Value)\r\n"
            + "Cache-Control: no-store\r\nX-Robots-Tag: noindex\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { try? handle.close(); connection.cancel(); return }
            guard error == nil, method == "GET" else { try? handle.close(); end(connection); return }
            stream(connection, handle)
        })
    }

    private func stream(_ connection: NWConnection, _ handle: FileHandle) {
        guard let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty else {
            try? handle.close()
            return end(connection)
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil { try? handle.close(); connection.cancel(); return }
            self?.stream(connection, handle)
        })
    }

    private func finish(_ connection: NWConnection, status: String) {
        let text = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] _ in self?.end(connection) })
    }

    private func end(_ connection: NWConnection) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}
