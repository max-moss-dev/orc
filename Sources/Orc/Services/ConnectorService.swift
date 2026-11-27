import AppKit
import Foundation

/// Accounts the user connected in Settings → Connectors, and the requests apps make through them.
///
/// Safety model:
/// - The credential stays in Orc. It lives in a file only the user can read (`OrcPM/Connectors/<id>.json`, 0600),
///   like the GitHub token: Orc is ad-hoc signed, so the Keychain would ask for the password after every rebuild.
/// - An app must list the connector in its manifest's `connections`, and the user approves each app once.
/// - Orc sends requests only to the connector's own API address, checks every write against `ConnectorPolicy`
///   and limits how often an app may call. The page gets the response body, never the token.
@MainActor
final class ConnectorService: ObservableObject {
    static let shared = ConnectorService()

    struct Account: Codable, Equatable {
        var token: String
        /// Productive: the organization id. Instagram: the Instagram professional account id.
        var organizationID: String
        var personID: String?
        var personName: String?
        var organizationName: String?
        var connectedAt: Date
        /// Instagram: the account's @username.
        var username: String?
        /// Instagram: the https address of the user's tunnel to `MediaShareServer` (see docs/connectors.md).
        var publicBaseURL: String?
    }

    struct ConnectorError: LocalizedError {
        let code: String
        let message: String
        var errorDescription: String? { message }
    }

    @Published private(set) var accounts: [ConnectorID: Account] = [:]
    @Published var busy = false
    @Published var error: String?

    private static let approvalKey = "connectorApprovals"
    private var recentCalls: [String: [Date]] = [:]

    private init() {
        for connector in ConnectorID.allCases {
            if let data = try? Data(contentsOf: Self.file(connector)),
               let account = try? JSONDecoder.connectors.decode(Account.self, from: data) {
                accounts[connector] = account
            }
        }
    }

    // MARK: Connecting

    func connect(_ connector: ConnectorID, token rawToken: String, organizationID rawOrganization: String) async {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let organization = rawOrganization.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, organization.range(of: "^[0-9]+$", options: .regularExpression) != nil else {
            error = "Enter the token and the numeric organization ID."
            return
        }
        busy = true
        error = nil
        defer { busy = false }
        var account = Account(token: token, organizationID: organization, connectedAt: Date())
        do {
            // Productive has no "me" endpoint; the token's own membership in the organization names the person.
            let (status, body) = try await send(connector, account: account, method: "GET", path: "/organization_memberships",
                                                query: [URLQueryItem(name: "include", value: "person,organization")], body: nil)
            guard status == 200 else {
                error = status == 401 || status == 403 ? "Productive did not accept the token or organization ID." : "Productive answered \(status)."
                return
            }
            Self.fillIdentity(&account, from: body)
            try save(connector, account)
            accounts[connector] = account
            AppLog.info("Connected \(connector.title) as \(account.personName ?? "unknown person")", source: "connectors")
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Instagram: a long-lived access token, the Instagram professional account id and, optionally, the tunnel address
    /// for public media links. Checks the token with one GET of the account's id and username.
    func connectInstagram(token rawToken: String, accountID rawAccount: String, publicBaseURL rawBase: String) async {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let accountID = rawAccount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, accountID.range(of: "^[0-9]{5,40}$", options: .regularExpression) != nil else {
            error = "Enter the access token and the numeric Instagram account ID."
            return
        }
        let base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBase = base.isEmpty ? nil : MediaShareRegistry.cleanBase(base)
        guard base.isEmpty || cleanBase != nil else {
            error = "The public media address must be an https address such as https://name.trycloudflare.com."
            return
        }
        busy = true
        error = nil
        defer { busy = false }
        var account = Account(token: token, organizationID: accountID, connectedAt: Date(), publicBaseURL: cleanBase)
        do {
            let (status, body) = try await send(.instagram, account: account, method: "GET", path: "/\(accountID)",
                                                query: [URLQueryItem(name: "fields", value: "id,username")], body: nil)
            let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            guard status == 200, root?["id"] as? String == accountID else {
                let message = ((root?["error"] as? [String: Any])?["message"] as? String).map { ": " + $0 } ?? ""
                error = "Instagram did not accept the token or account ID (\(status))\(message)."
                return
            }
            account.username = root?["username"] as? String
            try save(.instagram, account)
            accounts[.instagram] = account
            AppLog.info("Connected Instagram as @\(account.username ?? "unknown")", source: "connectors")
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Instagram: change the tunnel address later (free tunnels get a new one each run). Empty turns public links off.
    func setPublicBaseURL(_ raw: String) {
        guard var account = accounts[.instagram] else { return }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = text.isEmpty ? nil : MediaShareRegistry.cleanBase(text)
        guard text.isEmpty || clean != nil else {
            error = "The public media address must be an https address such as https://name.trycloudflare.com."
            return
        }
        account.publicBaseURL = clean
        do {
            try save(.instagram, account)
            accounts[.instagram] = account
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func disconnect(_ connector: ConnectorID) {
        try? FileManager.default.removeItem(at: Self.file(connector))
        accounts[connector] = nil
        AppLog.info("Disconnected \(connector.title)", source: "connectors")
    }

    /// Apps the user allowed to use a connector, as `name (access)`, for the Settings list.
    func approvedApps(_ connector: ConnectorID, apps: [MiniAppDefinition]) -> [(app: MiniAppDefinition, access: ConnectorAccess)] {
        let approved = Set(UserDefaults.standard.stringArray(forKey: Self.approvalKey) ?? [])
        return apps.compactMap { app in
            guard let spec = app.runtimeWebManifest?.connections?.first(where: { $0.id == connector }),
                  approved.contains(Self.approvalToken(app, spec)) else { return nil }
            return (app, spec.access)
        }
    }

    func revoke(_ connector: ConnectorID, app: MiniAppDefinition) {
        let prefix = "\(app.runtimeID ?? app.id.uuidString)|\(connector.rawValue)|"
        let approved = (UserDefaults.standard.stringArray(forKey: Self.approvalKey) ?? []).filter { !$0.hasPrefix(prefix) }
        UserDefaults.standard.set(approved, forKey: Self.approvalKey)
        objectWillChange.send()
    }

    // MARK: Bridge

    /// `orc.connections.status(id)`: whether the account is connected and who it is. No token.
    func status(app: MiniAppDefinition, params: [String: Any]) throws -> [String: Any] {
        let (connector, spec) = try declared(app, params)
        guard let account = accounts[connector] else { return ["id": connector.rawValue, "connected": false] }
        if connector == .instagram { return Self.instagramStatus(account, access: spec.access, approved: isApproved(app, spec)) }
        var result: [String: Any] = ["id": connector.rawValue, "connected": true, "access": spec.access.rawValue,
                                     "approved": isApproved(app, spec), "organizationId": account.organizationID]
        if let person = account.personID { result["personId"] = person }
        if let name = account.personName { result["personName"] = name }
        if let name = account.organizationName { result["organizationName"] = name }
        return result
    }

    /// Instagram status for the page: account id, username and whether public media links are set up. Never the token.
    nonisolated static func instagramStatus(_ account: Account, access: ConnectorAccess, approved: Bool) -> [String: Any] {
        var result: [String: Any] = ["id": ConnectorID.instagram.rawValue, "connected": true, "access": access.rawValue,
                                     "approved": approved, "accountId": account.organizationID,
                                     "publicUrls": account.publicBaseURL != nil]
        if let name = account.username { result["username"] = name }
        return result
    }

    /// `orc.connections.request(id, {method, path, query, body})`.
    func request(app: MiniAppDefinition, params: [String: Any]) async throws -> [String: Any] {
        let (connector, spec) = try declared(app, params)
        guard let account = accounts[connector] else {
            throw ConnectorError(code: "not_connected", message: "\(connector.title) is not connected. Connect it in Orc Settings → Connectors.")
        }
        let method = (params["method"] as? String ?? "GET").uppercased()
        let path = params["path"] as? String ?? ""
        let body = params["body"]
        do {
            try ConnectorPolicy.check(connector: connector, access: spec.access, method: method, path: path, body: body,
                                      accountID: connector == .instagram ? account.organizationID : nil)
        }
        catch let denied as ConnectorPolicy.Denied { throw ConnectorError(code: "permission_denied", message: denied.message) }
        guard approve(app, spec) else {
            throw ConnectorError(code: "permission_denied", message: "The user did not allow \(app.name) to use \(connector.title).")
        }
        try throttle(app, connector)
        var bodyData: Data?
        if connector == .instagram, let fields = body as? [String: Any] {
            bodyData = ConnectorPolicy.formBody(fields)
        } else if let body, !(body is NSNull) {
            bodyData = try JSONSerialization.data(withJSONObject: body)
            guard bodyData!.count <= ConnectorPolicy.maxBodyBytes else {
                throw ConnectorError(code: "invalid_parameters", message: "Request body is too large")
            }
        }
        let (status, raw) = try await send(connector, account: account, method: method, path: path,
                                           query: ConnectorPolicy.queryItems(params["query"]), body: bodyData)
        let data = ConnectorPolicy.redact(raw, secret: account.token)
        if method != "GET" { AppLog.info("\(method) \(path) → \(status)", source: "connectors", app: app.logKey) }
        // Published: Instagram has fetched the media, so the app's public links close at once.
        if connector == .instagram, method == "POST", path.hasSuffix("/media_publish"), (200..<300).contains(status) {
            MediaShareServer.shared.close(owner: Self.owner(app))
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        let json = text.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
        return ["status": status, "ok": (200..<300).contains(status), "body": json ?? text]
    }

    // MARK: Public media links

    /// `orc.media.publicUrl(id)`: a short-lived https link to one library file, for the Instagram Graph API.
    /// Only apps that declare the instagram connection, after the user allowed them.
    func publicURL(app: MiniAppDefinition, params: [String: Any]) async throws -> [String: Any] {
        let (_, spec) = try declared(app, ["id": ConnectorID.instagram.rawValue])
        guard let account = accounts[.instagram] else {
            throw ConnectorError(code: "not_connected", message: "Instagram is not connected. Connect it in Orc Settings → Connectors.")
        }
        guard let base = account.publicBaseURL else {
            throw ConnectorError(code: "not_configured", message: "Set the public media address in Orc Settings → Connectors → Instagram.")
        }
        guard let id = params["id"] as? String, !id.isEmpty else {
            throw ConnectorError(code: "invalid_parameters", message: "Pass the id of a media library file.")
        }
        guard approve(app, spec) else {
            throw ConnectorError(code: "permission_denied", message: "The user did not allow \(app.name) to use Instagram.")
        }
        let (item, file): (MediaItem, URL)
        do { (item, file) = try MediaLibrary.shared.itemAndFile(id: id) }
        catch let error as MediaLibrary.LibraryError { throw ConnectorError(code: error.code, message: error.message) }
        do {
            let link = try await MediaShareServer.shared.open(owner: Self.owner(app), mediaID: item.id, kind: item.kind,
                                                              mime: item.mime, file: file, base: base)
            return ["url": link.url, "kind": item.kind, "expiresAt": Int(link.expiresAt.timeIntervalSince1970 * 1000)]
        } catch let error as MediaShareServer.ShareError {
            throw ConnectorError(code: error.code, message: error.message)
        }
    }

    /// `orc.media.closePublicUrls(id?)`: closes one or all of the app's links.
    func closePublicURLs(app: MiniAppDefinition, params: [String: Any]) -> [String: Any] {
        ["closed": MediaShareServer.shared.close(owner: Self.owner(app), mediaID: params["id"] as? String)]
    }

    private static func owner(_ app: MiniAppDefinition) -> String { app.runtimeID ?? app.id.uuidString }

    // MARK: Helpers

    private func declared(_ app: MiniAppDefinition, _ params: [String: Any]) throws -> (ConnectorID, AppConnectionSpec) {
        guard let connector = ConnectorID(rawValue: params["id"] as? String ?? "") else {
            throw ConnectorError(code: "invalid_parameters", message: "Unknown connector; available: " + ConnectorID.allCases.map(\.rawValue).joined(separator: ", "))
        }
        guard let spec = app.runtimeWebManifest?.connections?.first(where: { $0.id == connector }) else {
            throw ConnectorError(code: "permission_denied", message: "\(app.name) does not declare \(connector.rawValue); add it to connections in its manifest")
        }
        return (connector, spec)
    }

    private static func approvalToken(_ app: MiniAppDefinition, _ spec: AppConnectionSpec) -> String {
        "\(app.runtimeID ?? app.id.uuidString)|\(spec.id.rawValue)|\(spec.access.rawValue)"
    }

    private func isApproved(_ app: MiniAppDefinition, _ spec: AppConnectionSpec) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Self.approvalKey) ?? []).contains(Self.approvalToken(app, spec))
    }

    /// Asks once per app and access level. Raising read to write asks again.
    private func approve(_ app: MiniAppDefinition, _ spec: AppConnectionSpec) -> Bool {
        if isApproved(app, spec) { return true }
        let alert = NSAlert()
        alert.messageText = "Let \(app.name) use your \(spec.id.title) account?"
        let what: String
        switch (spec.id, spec.access) {
        case (.instagram, .write):
            what = "It can read your Instagram account data and publish posts to it. To publish, Orc gives Instagram a short-lived public link to each chosen photo or video through your tunnel, and closes it after publishing."
        case (_, .write):
            what = "It can read your \(spec.id.title) data, log time, start and stop timers and change a task's status."
        case (_, .read):
            what = "It can read your \(spec.id.title) data. It cannot change anything."
        }
        alert.informativeText = [spec.reason, what, "Orc keeps the token; the app never sees it. You can revoke this in Settings → Connectors."]
            .compactMap { $0 }.joined(separator: "\n\n")
        alert.addButton(withTitle: "Don't Allow")
        alert.addButton(withTitle: "Allow")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        var approved = (UserDefaults.standard.stringArray(forKey: Self.approvalKey) ?? [])
        approved.append(Self.approvalToken(app, spec))
        UserDefaults.standard.set(approved, forKey: Self.approvalKey)
        objectWillChange.send()
        return true
    }

    /// At most 30 calls per 10 seconds per app and connector; Productive allows 100 per 10 seconds per token.
    private func throttle(_ app: MiniAppDefinition, _ connector: ConnectorID) throws {
        let key = "\(app.id.uuidString)|\(connector.rawValue)"
        let now = Date()
        let recent = (recentCalls[key] ?? []).filter { now.timeIntervalSince($0) < 10 }
        guard recent.count < 30 else {
            recentCalls[key] = recent
            throw ConnectorError(code: "rate_limited", message: "Too many \(connector.title) requests; wait a few seconds")
        }
        recentCalls[key] = recent + [now]
    }

    private func send(_ connector: ConnectorID, account: Account, method: String, path: String,
                      query: [URLQueryItem], body: Data?) async throws -> (Int, Data) {
        var components = URLComponents(url: connector.baseURL.appendingPathComponent(String(path.dropFirst())), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url, url.host == connector.baseURL.host else {
            throw ConnectorError(code: "invalid_parameters", message: "Bad request address")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.httpBody = body
        switch connector {
        case .instagram:
            // A header, never the query string, so the token does not end up in URLs or logs.
            request.setValue("Bearer \(account.token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        case .productive:
            request.setValue(account.token, forHTTPHeaderField: "X-Auth-Token")
            request.setValue(account.organizationID, forHTTPHeaderField: "X-Organization-Id")
            request.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    nonisolated static func fillIdentity(_ account: inout Account, from data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let memberships = root["data"] as? [[String: Any]] ?? []
        let included = root["included"] as? [[String: Any]] ?? []
        let membership = memberships.first {
            (($0["relationships"] as? [String: Any])?["organization"] as? [String: Any])
                .flatMap { $0["data"] as? [String: Any] }?["id"] as? String == account.organizationID
        } ?? memberships.first
        let relationships = membership?["relationships"] as? [String: Any]
        let personID = ((relationships?["person"] as? [String: Any])?["data"] as? [String: Any])?["id"] as? String
        account.personID = personID
        for item in included {
            let attributes = item["attributes"] as? [String: Any] ?? [:]
            if item["type"] as? String == "people", item["id"] as? String == personID {
                account.personName = [attributes["first_name"], attributes["last_name"]].compactMap { $0 as? String }.joined(separator: " ")
            }
            if item["type"] as? String == "organizations", item["id"] as? String == account.organizationID {
                account.organizationName = attributes["name"] as? String
            }
        }
    }

    private static func file(_ connector: ConnectorID) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OrcPM/Connectors/\(connector.rawValue).json")
    }

    private func save(_ connector: ConnectorID, _ account: Account) throws {
        let url = Self.file(connector)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder.connectors.encode(account)
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw ConnectorError(code: "save_failed", message: "Could not save the connection")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

private extension JSONEncoder {
    static var connectors: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
}

private extension JSONDecoder {
    static var connectors: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
