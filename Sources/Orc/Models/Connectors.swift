import Foundation

/// An outside account the user connects once in Settings → Connectors. Apps reach it only through Orc:
/// they declare it in the manifest's `connections`, the user approves each app once, and Orc adds the
/// credential to every request. The page and its backend never see the token. See docs/connectors.md.
enum ConnectorID: String, Codable, CaseIterable, Identifiable, Sendable {
    case productive
    case instagram

    var id: String { rawValue }

    var title: String {
        switch self {
        case .productive: "Productive"
        case .instagram: "Instagram"
        }
    }

    var icon: String {
        switch self {
        case .productive: "checklist"
        case .instagram: "camera"
        }
    }

    /// Every request goes to this address; an app passes only the path after it.
    var baseURL: URL {
        switch self {
        case .productive: URL(string: "https://api.productive.io/api/v2")!
        // Instagram Graph API (Content Publishing) for an Instagram professional account linked to a Facebook Page.
        case .instagram: URL(string: "https://graph.facebook.com/v21.0")!
        }
    }
}

/// How much an app may do with a connection.
enum ConnectorAccess: String, Codable, Sendable {
    /// GET requests only.
    case read
    /// GET plus the narrow set of writes the connector allows (see `ConnectorPolicy`).
    case write
}

/// One entry of the manifest's `connections`: `"productive"` or `{"id": "productive", "access": "write"}`.
struct AppConnectionSpec: Codable, Equatable, Sendable {
    var id: ConnectorID
    var access: ConnectorAccess
    /// Shown in the approval question: what the app does with the account.
    var reason: String?

    init(id: ConnectorID, access: ConnectorAccess = .read, reason: String? = nil) {
        self.id = id
        self.access = access
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case id, access, reason }

    init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            guard let id = ConnectorID(rawValue: name) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown connector \(name)"))
            }
            self.init(id: id)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try container.decode(ConnectorID.self, forKey: .id),
                  access: (try? container.decodeIfPresent(ConnectorAccess.self, forKey: .access)) ?? .read,
                  reason: try container.decodeIfPresent(String.self, forKey: .reason))
    }

    /// Unknown connectors and duplicates are dropped so a manifest from a newer Orc still loads.
    static func normalized(_ specs: [LenientConnection]?) -> [AppConnectionSpec]? {
        var seen = Set<ConnectorID>()
        let list = (specs ?? []).compactMap(\.spec).filter { seen.insert($0.id).inserted }
        return list.isEmpty ? nil : list
    }

    /// Decodes one entry without failing the whole list.
    struct LenientConnection: Decodable {
        let spec: AppConnectionSpec?
        init(from decoder: Decoder) throws { spec = try? AppConnectionSpec(from: decoder) }
    }
}

/// What a request through a connector may do. Pure, so it is tested without the network.
enum ConnectorPolicy {
    struct Denied: Error, Equatable { let message: String }

    static let maxBodyBytes = 64 * 1024

    /// Checks method, path and body. `path` is relative to the connector's base URL, such as `/tasks`.
    /// `accountID` is the connected account's own id where the connector has one (Instagram): writes must target it.
    static func check(connector: ConnectorID, access: ConnectorAccess, method: String, path: String, body: Any?,
                      accountID: String? = nil) throws {
        let method = method.uppercased()
        guard path.hasPrefix("/"), !path.contains(".."), !path.contains("//"), !path.contains("?"), !path.contains("#"),
              path.range(of: "^[A-Za-z0-9_/\\-]+$", options: .regularExpression) != nil else {
            throw Denied(message: "Pass a plain API path such as /tasks; put filters in query")
        }
        if method == "GET" { return }
        guard access == .write else {
            throw Denied(message: "This app has read access to \(connector.title); declare \"access\": \"write\" in its connections")
        }
        switch connector {
        case .productive: try checkProductiveWrite(method: method, path: path, body: body)
        case .instagram: try checkInstagramWrite(method: method, path: path, body: body, accountID: accountID)
        }
    }

    static let instagramWrites = "POST /{account-id}/media (one image or video, a carousel item, or a carousel of 2–10 children) and POST /{account-id}/media_publish {creation_id}"
    static let instagramCaptionLimit = 2200

    /// Writes for Instagram: create a media container on the connected account and publish it. Nothing else
    /// (no comments, no deletes, no profile or other accounts). Every body field is checked by name and type.
    private static func checkInstagramWrite(method: String, path: String, body: Any?, accountID: String?) throws {
        let parts = path.split(separator: "/").map(String.init)
        let deny = { (why: String) in Denied(message: "\(method) \(path): \(why). Allowed writes: \(instagramWrites)") }
        guard method == "POST", parts.count == 2, isNumericID(parts[0]) else { throw deny("not allowed for apps") }
        if let accountID, parts[0] != accountID { throw deny("apps may publish only to the connected account") }
        guard let fields = body as? [String: Any] else { throw deny("pass the fields as a JSON object in body") }
        switch parts[1] {
        case "media":
            try checkInstagramContainer(fields, deny: deny)
        case "media_publish":
            guard Set(fields.keys) == ["creation_id"], let id = idString(fields["creation_id"]), isNumericID(id) else {
                throw deny("media_publish takes only creation_id, the id of a media container")
            }
        default:
            throw deny("not allowed for apps")
        }
    }

    private static func checkInstagramContainer(_ fields: [String: Any], deny: (String) -> Denied) throws {
        let allowed: Set<String> = ["image_url", "video_url", "media_type", "caption", "is_carousel_item", "children", "share_to_feed"]
        if let extra = Set(fields.keys).subtracting(allowed).sorted().first { throw deny("field \(extra) is not allowed") }
        let type = fields["media_type"].map { $0 as? String ?? "?" }
        if let type, !["REELS", "VIDEO", "CAROUSEL"].contains(type) { throw deny("media_type must be REELS, VIDEO or CAROUSEL") }
        if let caption = fields["caption"] {
            guard let text = caption as? String, text.count <= instagramCaptionLimit else { throw deny("caption must be text of at most \(instagramCaptionLimit) characters") }
        }
        for key in ["is_carousel_item", "share_to_feed"] where fields[key] != nil {
            guard isBool(fields[key]) else { throw deny("\(key) must be true or false") }
        }
        let carouselItem = fields["is_carousel_item"] as? Bool == true
        let image = fields["image_url"], video = fields["video_url"]
        for url in [image, video].compactMap({ $0 }) where !isPublicHTTPS(url) {
            throw deny("media URLs must be plain https addresses")
        }
        if type == "CAROUSEL" {
            guard image == nil, video == nil, !carouselItem else { throw deny("a carousel takes children, not its own media") }
            guard let children = childIDs(fields["children"]), (2...10).contains(children.count) else {
                throw deny("children must list 2 to 10 container ids")
            }
            return
        }
        guard fields["children"] == nil else { throw deny("children belong to media_type CAROUSEL") }
        switch (image, video) {
        case (.some, nil):
            guard type == nil else { throw deny("an image takes no media_type") }
        case (nil, .some):
            guard type == (carouselItem ? "VIDEO" : "REELS") else {
                throw deny(carouselItem ? "a video carousel item needs media_type VIDEO" : "a video post needs media_type REELS")
            }
        default:
            throw deny("pass exactly one of image_url or video_url")
        }
    }

    private static func isNumericID(_ s: String) -> Bool { s.range(of: "^[0-9]{1,40}$", options: .regularExpression) != nil }

    private static func idString(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber, !isBool(n) { return n.stringValue }
        return nil
    }

    private static func isBool(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    private static func childIDs(_ value: Any?) -> [String]? {
        let list: [String]?
        if let s = value as? String { list = s.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
        else if let a = value as? [Any] { list = a.map { idString($0) ?? "" } }
        else { list = nil }
        guard let list, list.allSatisfy(isNumericID) else { return nil }
        return list
    }

    private static func isPublicHTTPS(_ value: Any) -> Bool {
        guard let text = value as? String, text.count <= 2048, let url = URLComponents(string: text),
              url.scheme == "https", let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              !text.contains(where: { $0.isWhitespace }) else { return false }
        return true
    }

    /// Form body for the Graph API: sorted `key=value` pairs, booleans as true/false, lists joined with commas.
    static func formBody(_ fields: [String: Any]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        func text(_ value: Any) -> String {
            if isBool(value) { return (value as? Bool) == true ? "true" : "false" }
            if let list = value as? [Any] { return list.map(text).joined(separator: ",") }
            if let n = value as? NSNumber { return n.stringValue }
            return value as? String ?? ""
        }
        let pairs = fields.keys.sorted().map { "\(encode($0))=\(encode(text(fields[$0]!)))" }
        return Data(pairs.joined(separator: "&").utf8)
    }

    /// Replaces every copy of the secret in a response before the app sees it (Graph API paging links carry
    /// `access_token=` in their query).
    static func redact(_ data: Data, secret: String) -> Data {
        guard secret.count >= 8, let text = String(data: data, encoding: .utf8) else { return data }
        var result = text.replacingOccurrences(of: secret, with: "[token]")
        if let encoded = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics), encoded != secret {
            result = result.replacingOccurrences(of: encoded, with: "[token]")
        }
        result = result.replacingOccurrences(of: "access_token=[^&\"\\s]+", with: "access_token=[token]", options: .regularExpression)
        return Data(result.utf8)
    }

    /// Writes for Productive: log time and run timers for the user, and move a task to another workflow status.
    /// Nothing else (no deletes, no edits to titles, budgets, people or invoices).
    private static func checkProductiveWrite(method: String, path: String, body: Any?) throws {
        let parts = path.split(separator: "/").map(String.init)
        let isID = { (s: String) in s.range(of: "^[0-9]+$", options: .regularExpression) != nil }
        switch (method, parts.count) {
        case ("POST", 1) where parts[0] == "time_entries" || parts[0] == "timers":
            return
        case ("PATCH", 2) where parts[0] == "time_entries" && isID(parts[1]):
            return
        case ("PATCH", 3) where parts[0] == "timers" && isID(parts[1]) && parts[2] == "stop":
            return
        case ("PATCH", 2) where parts[0] == "tasks" && isID(parts[1]):
            // Only the workflow status may change.
            let data = (body as? [String: Any])?["data"] as? [String: Any]
            let attributes = data?["attributes"] as? [String: Any] ?? [:]
            let relationships = data?["relationships"] as? [String: Any] ?? [:]
            guard attributes.isEmpty, Set(relationships.keys) == ["workflow_status"] else {
                throw Denied(message: "Apps may only change a Productive task's workflow_status")
            }
            return
        default:
            throw Denied(message: "\(method) \(path) is not allowed for apps. Allowed writes: POST /time_entries, PATCH /time_entries/{id}, POST /timers, PATCH /timers/{id}/stop, PATCH /tasks/{id} (workflow_status only)")
        }
    }

    /// Query values become `key=value` pairs; nested objects use Productive's `filter[key]` form already in the key.
    /// `access_token` is dropped: the credential always comes from Orc.
    static func queryItems(_ query: Any?) -> [URLQueryItem] {
        guard let query = query as? [String: Any] else { return [] }
        return query.keys.sorted().filter { $0.lowercased() != "access_token" }.flatMap { key -> [URLQueryItem] in
            switch query[key] {
            case let list as [Any]: return [URLQueryItem(name: key, value: list.map { "\($0)" }.joined(separator: ","))]
            case let value as String: return [URLQueryItem(name: key, value: value)]
            case let value as NSNumber: return [URLQueryItem(name: key, value: value.stringValue)]
            default: return []
            }
        }
    }
}
