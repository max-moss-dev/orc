import Foundation

/// An outside account the user connects once in Settings → Connectors. Apps reach it only through Orc:
/// they declare it in the manifest's `connections`, the user approves each app once, and Orc adds the
/// credential to every request. The page and its backend never see the token. See docs/connectors.md.
enum ConnectorID: String, Codable, CaseIterable, Identifiable, Sendable {
    case productive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .productive: "Productive"
        }
    }

    var icon: String {
        switch self {
        case .productive: "checklist"
        }
    }

    /// Every request goes to this address; an app passes only the path after it.
    var baseURL: URL {
        switch self {
        case .productive: URL(string: "https://api.productive.io/api/v2")!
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
    static func check(connector: ConnectorID, access: ConnectorAccess, method: String, path: String, body: Any?) throws {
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
        }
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
    static func queryItems(_ query: Any?) -> [URLQueryItem] {
        guard let query = query as? [String: Any] else { return [] }
        return query.keys.sorted().flatMap { key -> [URLQueryItem] in
            switch query[key] {
            case let list as [Any]: return [URLQueryItem(name: key, value: list.map { "\($0)" }.joined(separator: ","))]
            case let value as String: return [URLQueryItem(name: key, value: value)]
            case let value as NSNumber: return [URLQueryItem(name: key, value: value.stringValue)]
            default: return []
            }
        }
    }
}
