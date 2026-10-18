import CryptoKit
import Foundation
import Network

struct DeliveryRequest {
    var method: String
    var path: String
    var query: [String: String]
    var rawQuery: String?
    var headers: [String: String]
    var body: Data
    var remoteHost: String

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    var cookies: [String: String] {
        var result: [String: String] = [:]
        for part in (header("cookie") ?? "").split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { result[pair[0]] = pair[1] }
        }
        return result
    }

    var jsonBody: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }

    /// Parses one request from the buffer. Returns nil while more bytes are needed.
    static func parse(_ buffer: Data, remoteHost: String) throws -> (DeliveryRequest, Int)? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > 64 * 1024 { throw DeliveryHTTPError.tooLarge }
            return nil
        }
        guard let head = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            throw DeliveryHTTPError.malformed
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { throw DeliveryHTTPError.malformed }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard length >= 0, length <= 25_000_000 else { throw DeliveryHTTPError.tooLarge }
        let bodyStart = headerEnd.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return nil }
        let body = buffer[bodyStart..<(bodyStart + length)]

        let target = String(requestLine[1])
        let components = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let path = components?.percentEncodedPath.removingPercentEncoding ?? target
        let request = DeliveryRequest(method: String(requestLine[0]).uppercased(), path: path, query: query,
                                      rawQuery: components?.percentEncodedQuery, headers: headers, body: Data(body), remoteHost: remoteHost)
        return (request, bodyStart - buffer.startIndex + length)
    }
}

enum DeliveryHTTPError: Error {
    case malformed
    case tooLarge
}

struct DeliveryResponse {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()
    /// When set, the body is relayed in chunks as the stream produces them and `body` is ignored.
    var stream: AsyncThrowingStream<Data, Error>?

    static func json(_ object: Any, status: Int = 200) -> DeliveryResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return DeliveryResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    static func error(_ code: String, _ message: String, status: Int) -> DeliveryResponse {
        json(["error": ["code": code, "message": message]], status: status)
    }

    static func html(_ text: String, status: Int = 200) -> DeliveryResponse {
        DeliveryResponse(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(text.utf8))
    }

    static func redirect(_ location: String) -> DeliveryResponse {
        DeliveryResponse(status: 302, headers: ["Location": location])
    }

    func serialized() -> Data {
        head(contentLength: String(body.count)) + body
    }

    /// Head of a streamed response: chunked, so the connection can stay open as long as the backend writes.
    func streamHead() -> Data {
        head(contentLength: nil)
    }

    private func head(contentLength: String?) -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var headers = self.headers
        headers["Content-Length"] = contentLength
        headers["Transfer-Encoding"] = contentLength == nil ? "chunked" : nil
        headers["Connection"] = "close"
        headers["Cache-Control"] = headers["Cache-Control"] ?? "no-cache"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        return Data(head.utf8)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 204: "No Content"
        case 302: "Found"
        case 304: "Not Modified"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 429: "Too Many Requests"
        case 502: "Bad Gateway"
        default: "Status"
        }
    }

    static func contentType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "json", "webmanifest": "application/json; charset=utf-8"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "ico": "image/x-icon"
        case "woff2": "font/woff2"
        case "woff": "font/woff"
        case "mp3": "audio/mpeg"
        case "mp4": "video/mp4"
        case "wasm": "application/wasm"
        default: "application/octet-stream"
        }
    }
}

/// Minimal RFC 6455 server side: handshake, unfragmented text frames, ping and close.
enum DeliveryWebSocket {
    static func acceptKey(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    static func handshake(for request: DeliveryRequest) -> Data? {
        guard request.header("upgrade")?.lowercased() == "websocket",
              let key = request.header("sec-websocket-key") else { return nil }
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(acceptKey(for: key))\r\n\r\n"
        return Data(head.utf8)
    }

    enum Frame {
        case text(String)
        case ping(Data)
        case close
    }

    /// Parses one client frame. Returns nil while more bytes are needed.
    static func parse(_ buffer: Data) throws -> (Frame?, Int)? {
        let bytes = [UInt8](buffer.prefix(14))
        guard bytes.count >= 2 else { return nil }
        let opcode = bytes[0] & 0x0F
        let masked = bytes[1] & 0x80 != 0
        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = Int(bytes[2]) << 8 | Int(bytes[3])
            offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            length = bytes[2..<10].reduce(0) { $0 << 8 | Int($1) }
            offset = 10
        }
        guard length <= 5_000_000, masked else { throw DeliveryHTTPError.tooLarge }
        guard bytes.count >= offset + 4 else { return nil }
        let mask = Array(bytes[offset..<(offset + 4)])
        offset += 4
        guard buffer.count >= offset + length else { return nil }
        let start = buffer.startIndex + offset
        var payload = [UInt8](buffer[start..<(start + length)])
        for index in payload.indices { payload[index] ^= mask[index % 4] }
        let consumed = offset + length
        switch opcode {
        case 0x1: return (.text(String(decoding: payload, as: UTF8.self)), consumed)
        case 0x8: return (.close, consumed)
        case 0x9: return (.ping(Data(payload)), consumed)
        default: return (nil, consumed)
        }
    }

    static func frame(opcode: UInt8, payload: Data) -> Data {
        var data = Data([0x80 | opcode])
        if payload.count < 126 {
            data.append(UInt8(payload.count))
        } else if payload.count <= 0xFFFF {
            data.append(126)
            data.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
        } else {
            data.append(127)
            data.append(contentsOf: (0..<8).reversed().map { UInt8((payload.count >> ($0 * 8)) & 0xFF) })
        }
        return data + payload
    }
}

extension NWEndpoint {
    var hostString: String {
        guard case let .hostPort(host, _) = self else { return "" }
        switch host {
        case let .ipv4(address): return "\(address)"
        case let .ipv6(address):
            // IPv4 clients of a dual-stack listener show up as ::ffff:a.b.c.d.
            if let v4 = address.asIPv4 { return "\(v4)" }
            return "\(address)"
        case let .name(name, _): return name
        @unknown default: return ""
        }
    }
}

enum DeliveryNetwork {
    /// Only loopback and private / link-local addresses may talk to the delivery server.
    static func isLocal(_ host: String) -> Bool {
        let host = host.split(separator: "%").first.map(String.init) ?? host
        if host.hasPrefix("::ffff:") { return isLocal(String(host.dropFirst(7))) }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (127, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            default: return false
            }
        }
        let lower = host.lowercased()
        return lower == "::1" || lower.hasPrefix("fe80") || lower.hasPrefix("fc") || lower.hasPrefix("fd")
    }

    /// The Mac's private IPv4 addresses, Wi-Fi / Ethernet first.
    static func lanAddresses() -> [String] {
        var result: [(String, String)] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            guard isLocal(ip), !ip.hasPrefix("169.254") else { continue }
            result.append((String(cString: entry.pointee.ifa_name), ip))
        }
        return result.sorted { ($0.0.hasPrefix("en") ? 0 : 1, $0.0) < ($1.0.hasPrefix("en") ? 0 : 1, $1.0) }.map(\.1)
    }
}
