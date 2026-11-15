import Foundation

/// A chat-generated app is data until the host validates and installs it.
struct ChatMiniAppArtifact: Decodable {
    /// Required to create an app; an update may leave it out and keeps the app's current name.
    let name: String?
    let details: String?
    let icon: String?
    let html: String
    let operation: String?
    let targetAppID: UUID?
    let permissions: [RuntimeWebAppPermission]?
    /// Extra app files keyed by relative path (backend scripts, styles, data).
    let files: [String: String]?
    let backend: RuntimeWebAppBackend?
    /// Delivery target names; normalized on install (unknown names dropped, mac always kept).
    let targets: [String]?
    /// What the chat can do with the app; omitted on updates keeps the current ones.
    let tools: [AppToolSpec]?
    let skills: [AppSkillSpec]?
    /// Sites the app's web surface may open (needs the webSurface permission).
    let webHosts: [String]?
    /// Zones besides the main page, such as the Mac island; omitted on updates keeps the current ones.
    let surfaces: [AppSurface]?
    /// Keyboard shortcuts the app handles, listed in Orc's shortcuts window; omitted on updates keeps the current ones.
    let shortcuts: [AppShortcut]?
    /// Settings the app lists in Orc's Settings; omitted on updates keeps the current ones.
    let settings: [AppSettingSpec]?
    /// The app's tests; omitted on updates keeps the current ones.
    let tests: [AppTestSpec]?
    /// Outside accounts the app uses through Orc (see Connectors.swift); omitted on updates keeps the current ones.
    let connections: [AppConnectionSpec]?

    static let marker = "```orc-miniapp"

    static func extract(from response: String) throws -> (artifact: Self, visibleText: String)? {
        guard let start = response.range(of: marker) else { return nil }
        // A reply that was cut off at the model's output limit can start the app block again when it continues; the last start is the
        // whole app, and the half-written one before it is dropped.
        let last = response.range(of: marker, options: .backwards) ?? start
        let remaining = response[last.upperBound...]
        // The JSON ends where its top-level object closes, not at the next fence: app code often contains ``` itself
        // (markdown editors, code blocks), which would cut the JSON in the middle of a string.
        let json: Substring
        let end: Substring.Index
        if let object = jsonObjectRange(in: remaining) {
            json = remaining[object]
            let afterJSON = remaining[object.upperBound...]
            end = afterJSON.range(of: "```").map { $0.upperBound } ?? afterJSON.endIndex
        } else if let fence = remaining.range(of: "```", options: .backwards),
                  let closed = closingUnclosedObject(remaining[..<fence.lowerBound]) {
            // Models now and then drop the last closing brace (`"}` for `"}}`) before the closing fence; the block is otherwise whole.
            json = Substring(closed)
            end = fence.upperBound
        } else {
            throw ArtifactError.invalid("The app response was incomplete. Ask Chat to try again.")
        }
        guard json.utf8.count <= 2_000_000 else { throw ArtifactError.invalid("The generated app is too large.") }
        let artifact: Self
        do {
            artifact = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
        } catch {
            // Models now and then write a stray backslash in the code (`{\ before`); without it the JSON reads and the code still runs.
            guard let repaired = try? JSONDecoder().decode(Self.self, from: Data(droppingInvalidEscapes(json).utf8)) else {
                throw ArtifactError.invalid("The app JSON could not be read: " + describe(error))
            }
            artifact = repaired
        }
        let name = artifact.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let updating = artifact.operation == "update" || (artifact.operation == nil && artifact.targetAppID != nil)
        guard name.count <= 80, !artifact.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.isEmpty || updating else {
            throw ArtifactError.invalid("The generated app needs a name and HTML content.")
        }
        guard artifact.operation == nil || ["create", "update"].contains(artifact.operation!) else {
            throw ArtifactError.invalid("App operation must be create or update.")
        }
        if let backend = artifact.backend {
            guard RuntimeWebAppBackend.supportedRuntimes.contains(backend.runtime) else {
                throw ArtifactError.invalid("Backend runtime must be one of: " + RuntimeWebAppBackend.supportedRuntimes.joined(separator: ", ") + ".")
            }
            // The entry may come from files or, on updates, already exist in the app folder; install checks that.
            guard isSafeRelativePath(backend.entry) else {
                throw ArtifactError.invalid("Invalid backend entry path: " + backend.entry)
            }
        }
        for tool in artifact.tools ?? [] where tool.name.range(of: "^[A-Za-z][A-Za-z0-9_]{0,63}$", options: .regularExpression) == nil {
            throw ArtifactError.invalid("Invalid tool name: " + tool.name)
        }
        for host in artifact.webHosts ?? [] where !WebSurfaceService.isValidHost(host.lowercased()) {
            throw ArtifactError.invalid("Invalid web host (use a bare host like music.youtube.com): " + host)
        }
        for surface in artifact.surfaces ?? [] {
            if let entry = surface.entry, !isSafeRelativePath(entry) { throw ArtifactError.invalid("Invalid surface entry path: " + entry) }
        }
        for path in (artifact.files ?? [:]).keys where !isSafeRelativePath(path) || ["manifest.json", "index.html"].contains(path) {
            throw ArtifactError.invalid("Invalid app file path: " + path)
        }
        let visible = String(response[..<start.lowerBound]) + String(remaining[end...])
        return (artifact, visible.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The range of the first complete JSON object in `text`, skipping braces inside strings. Nil when it never closes.
    static func jsonObjectRange(in text: Substring) -> Range<Substring.Index>? {
        guard let open = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = open
        while index < text.endIndex {
            let char = text[index]
            if inString {
                if escaped { escaped = false }
                else if char == "\\" { escaped = true }
                else if char == "\"" { inString = false }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return open..<text.index(after: index) }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// `text` with the braces it leaves open closed, when it ends between values (not inside a string) and only a few are missing.
    static func closingUnclosedObject(_ text: Substring) -> String? {
        guard let open = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        for char in text[open...] {
            if inString {
                if escaped { escaped = false }
                else if char == "\\" { escaped = true }
                else if char == "\"" { inString = false }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return nil }
            }
        }
        guard !inString, (1...2).contains(depth) else { return nil }
        return text[open...].trimmingCharacters(in: .whitespacesAndNewlines) + String(repeating: "}", count: depth)
    }

    /// The JSON with every backslash inside a string that does not start a valid escape removed (`\ ` becomes ` `).
    static func droppingInvalidEscapes(_ json: Substring) -> String {
        var out = ""
        out.reserveCapacity(json.utf8.count)
        var inString = false
        var index = json.startIndex
        while index < json.endIndex {
            let char = json[index]
            let next = json.index(after: index)
            if inString, char == "\\" {
                guard next < json.endIndex else { break }
                if "\"\\/bfnrtu".contains(json[next]) { out.append(char); out.append(json[next]) }
                else { out.append(json[next]) }
                index = json.index(after: next)
                continue
            }
            if char == "\"" { inString.toggle() }
            out.append(char)
            index = next
        }
        return out
    }

    /// A short, readable reason for a decoding failure: what is wrong and where.
    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        func path(_ keys: [CodingKey]) -> String {
            keys.isEmpty ? "top level" : keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        }
        switch error {
        case .keyNotFound(let key, let context): return "missing \(key.stringValue) at \(path(context.codingPath))"
        case .typeMismatch(_, let context), .valueNotFound(_, let context): return "\(context.debugDescription) at \(path(context.codingPath))"
        case .dataCorrupted(let context):
            let underlying = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            return underlying ?? context.debugDescription
        @unknown default: return error.localizedDescription
        }
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !path.hasPrefix("/") && path.count <= 200
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }
    }

    enum ArtifactError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let message): message }
        }
    }
}
