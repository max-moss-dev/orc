import AppKit
import CryptoKit
import Foundation
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// One file in the shared media library.
struct MediaItem: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var mime: String
    /// image, video, audio or file; derived from `mime`.
    var kind: String
    var bytes: Int
    var sha256: String
    var createdAt: Date
    /// Id of the app that put the file in. Only that app may rename or delete it.
    var app: String
    var tags: [String]
    // Older rows used the original display name to derive the path. Freeze its extension on rename.
    var storageExtension: String? = nil
    /// Links only (kind `link`): the address the item points to. The name is the title.
    var url: String? = nil
    /// Links only: mime type of the small preview image kept beside the item (`<id>.thumb`).
    var thumbMime: String? = nil
    /// Free text, such as the prompt a generated image came from. At most 2000 characters.
    var note: String? = nil

    var json: [String: Any] {
        var row: [String: Any] = ["id": id, "name": name, "mime": mime, "kind": kind, "bytes": bytes, "sha256": sha256,
                                  "createdAt": Int(createdAt.timeIntervalSince1970 * 1000), "app": app, "tags": tags]
        if let url { row["url"] = url }
        if let note, !note.isEmpty { row["note"] = note }
        if thumbMime != nil { row["hasThumbnail"] = true }
        return row
    }
}

/// `window.orc.media`: one library of images, video, audio and other files that every app with the `media` permission
/// can use. It lives in `OrcPM/Media/`, beside `Apps/` and `Data/` and not inside them, so removing, trashing or
/// reinstalling an app never deletes what it saved. Files are stored once per content hash.
@MainActor
final class MediaLibrary {
    static let shared = MediaLibrary(
        root: PersistenceStore().stateURL.deletingLastPathComponent().appendingPathComponent("Media", isDirectory: true)
    )

    struct LibraryError: LocalizedError {
        let code: String
        let message: String
        var errorDescription: String? { message }
    }

    static let maxPutBytes = 200 * 1024 * 1024
    static let maxImportBytes: Int64 = 8 * 1024 * 1024 * 1024
    static let maxGetBytes = 64 * 1024 * 1024
    static let maxTags = 20
    static let maxThumbBytes = 2 * 1024 * 1024
    static let maxNoteLength = 2000
    /// Group colours the Library app knows how to draw.
    static let collectionTints: Set<String> = ["rose", "amber", "sage", "teal", "sky", "plum", "stone"]

    let root: URL
    private let manager = FileManager.default
    private var items: [MediaItem] = []
    private struct Collection: Codable {
        let id: String
        var name: String
        var itemIDs: Set<String>
        var tint: String? = nil
    }

    private var collections: [Collection]?
    private var loaded = false

    init(root: URL) {
        self.root = root
    }

    private var filesURL: URL { root.appendingPathComponent("files", isDirectory: true) }
    private var collectionsURL: URL { root.appendingPathComponent("collections.json") }
    private var indexURL: URL { root.appendingPathComponent("index.json") }

    func fileURL(for item: MediaItem) -> URL {
        filesURL.appendingPathComponent(Self.storedName(for: item))
    }

    func thumbURL(for item: MediaItem) -> URL {
        filesURL.appendingPathComponent("\(item.id).thumb")
    }

    // MARK: Calls

    /// params: data (a data: URL, or base64 together with mime), name?, mime?, tags?
    func put(params: [String: Any], appID: String) throws -> [String: Any] {
        guard let source = params["data"] as? String, !source.isEmpty else {
            throw LibraryError(code: "invalid_parameters", message: "Pass data as a data: URL, or as base64 together with mime.")
        }
        let (bytes, dataMime) = try Self.decode(source, mime: params["mime"] as? String)
        return try put(bytes: bytes, mime: dataMime, params: params, appID: appID)
    }

    /// Stores bytes already supplied by a native drag without a base64 round trip.
    func put(bytes: Data, mime: String, params: [String: Any], appID: String) throws -> [String: Any] {
        try load()
        guard !bytes.isEmpty else { throw LibraryError(code: "invalid_parameters", message: "The file is empty.") }
        guard bytes.count <= Self.maxPutBytes else {
            throw LibraryError(code: "too_large", message: "Files over \(Self.maxPutBytes / 1_048_576) MB are not accepted.")
        }
        let tags = Self.cleanTags(params["tags"])
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()

        if let index = items.firstIndex(where: { $0.sha256 == hash }) {
            return try duplicate(at: index, adding: tags)
        }

        let name = Self.cleanName(params["name"] as? String, mime: mime)
        let item = MediaItem(id: UUID().uuidString.lowercased(), name: name, mime: mime, kind: Self.kind(of: mime),
                             bytes: bytes.count, sha256: hash, createdAt: Date(), app: appID, tags: tags,
                             note: Self.cleanNote(params["note"]))
        try manager.createDirectory(at: filesURL, withIntermediateDirectories: true)
        try bytes.write(to: fileURL(for: item), options: .atomic)
        do { try save(items + [item]) } catch {
            try? manager.removeItem(at: fileURL(for: item))
            throw error
        }
        return ["item": item.json, "duplicate": false]
    }

    /// params: url (http or https), title?, thumbnail? (an image data: URL, at most 2 MB), note?, tags?.
    /// A link is an item of kind `link` with no real file: only its address, title and preview picture.
    func addLink(params: [String: Any], appID: String) throws -> [String: Any] {
        try load()
        let address = try Self.cleanURL(params["url"])
        let tags = Self.cleanTags(params["tags"])
        let descriptor = Data(#"{"url":\#(Self.jsonString(address))}"#.utf8)
        let hash = SHA256.hash(data: descriptor).map { String(format: "%02x", $0) }.joined()
        if let index = items.firstIndex(where: { $0.sha256 == hash }) {
            return try duplicate(at: index, adding: tags)
        }
        let host = URL(string: address)?.host ?? "link"
        var title = (params["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        title = String(title.replacingOccurrences(of: "\n", with: " ").prefix(120))
        var item = MediaItem(id: UUID().uuidString.lowercased(), name: title.isEmpty ? host : title,
                             mime: Self.linkMime, kind: "link", bytes: descriptor.count, sha256: hash, createdAt: Date(),
                             app: appID, tags: tags, storageExtension: "link", url: address, note: Self.cleanNote(params["note"]))
        var thumb: Data?
        if let source = params["thumbnail"] as? String, !source.isEmpty {
            let (bytes, mime) = try Self.decodeThumbnail(source)
            thumb = bytes
            item.thumbMime = mime
        }
        try manager.createDirectory(at: filesURL, withIntermediateDirectories: true)
        try descriptor.write(to: fileURL(for: item), options: .atomic)
        if let thumb { try thumb.write(to: thumbURL(for: item), options: .atomic) }
        do { try save(items + [item]) } catch {
            try? manager.removeItem(at: fileURL(for: item))
            try? manager.removeItem(at: thumbURL(for: item))
            throw error
        }
        return ["item": item.json, "duplicate": false]
    }

    /// Copies a file the app's backend wrote into the library, without passing its content through the page (so a
    /// video of several GB works). `source` must already be checked to lie inside the app's own data folder.
    /// params: name?, mime?, tags?. On APFS the copy is a clone, so it takes no extra disk space.
    func importFile(at source: URL, params: [String: Any], appID: String) throws -> [String: Any] {
        try load()
        let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize.map(Int64.init) else {
            throw LibraryError(code: "invalid_parameters", message: "The path is not a file.")
        }
        guard size > 0 else { throw LibraryError(code: "invalid_parameters", message: "The file is empty.") }
        guard size <= Self.maxImportBytes else {
            throw LibraryError(code: "too_large", message: "Files over \(Self.maxImportBytes / 1_073_741_824) GB are not accepted.")
        }
        let hash = try Self.sha256(of: source)
        let tags = Self.cleanTags(params["tags"])
        if let index = items.firstIndex(where: { $0.sha256 == hash }) {
            return try duplicate(at: index, adding: tags)
        }
        let ext = source.pathExtension.lowercased()
        let declared = (params["mime"] as? String)?.lowercased()
        let mime = declared.flatMap { $0.range(of: #"^[a-z0-9.+-]+/[a-z0-9.+-]+$"#, options: .regularExpression) != nil ? $0 : nil }
            ?? Self.mime(forExtension: ext)
        let name = Self.cleanName(params["name"] as? String ?? source.lastPathComponent, mime: mime)
        let item = MediaItem(id: UUID().uuidString.lowercased(), name: name, mime: mime, kind: Self.kind(of: mime),
                             bytes: Int(size), sha256: hash, createdAt: Date(), app: appID, tags: tags)
        try manager.createDirectory(at: filesURL, withIntermediateDirectories: true)
        try manager.copyItem(at: source, to: fileURL(for: item))
        do { try save(items + [item]) } catch {
            try? manager.removeItem(at: fileURL(for: item))
            throw error
        }
        return ["item": item.json, "duplicate": false]
    }

    /// params: kind?, tag?, app?, query? (matches name and tags), limit? (default 100, at most 500), offset?
    func list(params: [String: Any]) throws -> [String: Any] {
        try load()
        let kind = (params["kind"] as? String)?.lowercased()
        let tag = (params["tag"] as? String)?.lowercased()
        let app = params["app"] as? String
        let query = (params["query"] as? String)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var members: Set<String>?
        if params["collectionId"] != nil {
            let all = try loadCollections()
            members = all[try collectionIndex(params["collectionId"], in: all)].itemIDs
        }
        let matches = items.filter { item in
            (members?.contains(item.id) ?? true)
                && (kind == nil || item.kind == kind)
                && (tag == nil || item.tags.contains(tag!))
                && (app == nil || item.app == app)
                && (query == nil || query!.isEmpty || item.name.lowercased().contains(query!) || item.tags.contains { $0.contains(query!) }
                    || (item.url?.lowercased().contains(query!) ?? false) || (item.note?.lowercased().contains(query!) ?? false))
        }.sorted { $0.createdAt > $1.createdAt }
        let limit = min(max((params["limit"] as? Int) ?? 100, 1), 500)
        let offset = max((params["offset"] as? Int) ?? 0, 0)
        let page = matches.dropFirst(offset).prefix(limit)
        return ["items": page.map(\.json), "total": matches.count]
    }

    /// params: id. Returns the item and its content as a data: URL.
    func get(params: [String: Any]) throws -> [String: Any] {
        let item = try find(params)
        if item.kind == "link" {
            // The content of a link is its preview picture (when it has one).
            var result: [String: Any] = ["item": item.json]
            if let mime = item.thumbMime, let data = try? Data(contentsOf: thumbURL(for: item)) {
                result["dataURL"] = "data:\(mime);base64,\(data.base64EncodedString())"
            }
            return result
        }
        guard item.bytes <= Self.maxGetBytes else {
            throw LibraryError(code: "too_large", message: "This file is over \(Self.maxGetBytes / 1_048_576) MB and cannot be read through the page API.")
        }
        guard let data = try? Data(contentsOf: fileURL(for: item)) else {
            throw LibraryError(code: "missing_file", message: "The file is missing from the library folder.")
        }
        return ["item": item.json, "dataURL": "data:\(item.mime);base64,\(data.base64EncodedString())"]
    }

    /// params: id, name?, tags?. Only the app that put the file in may change it (or an app with `mediaManage`).
    func update(params: [String: Any], appID: String, manage: Bool = false) throws -> [String: Any] {
        var item = try find(params)
        try requireOwner(item, appID: appID, manage: manage)
        if let name = params["name"] as? String {
            item.storageExtension = (Self.storedName(for: item) as NSString).pathExtension
            item.name = Self.cleanName(name, mime: item.mime)
        }
        if params["tags"] != nil { item.tags = Self.cleanTags(params["tags"]) }
        if params["note"] != nil { item.note = Self.cleanNote(params["note"]) }
        if item.kind == "link" {
            if params["url"] != nil {
                let address = try Self.cleanURL(params["url"])
                let descriptor = Data(#"{"url":\#(Self.jsonString(address))}"#.utf8)
                try descriptor.write(to: fileURL(for: item), options: .atomic)
                item.url = address
                item.bytes = descriptor.count
                item.sha256 = SHA256.hash(data: descriptor).map { String(format: "%02x", $0) }.joined()
            }
            if let source = params["thumbnail"] as? String, !source.isEmpty {
                let (bytes, mime) = try Self.decodeThumbnail(source)
                try bytes.write(to: thumbURL(for: item), options: .atomic)
                item.thumbMime = mime
            } else if params["thumbnail"] is NSNull || (params["thumbnail"] as? String)?.isEmpty == true {
                try? manager.removeItem(at: thumbURL(for: item))
                item.thumbMime = nil
            }
        }
        try save(items.map { $0.id == item.id ? item : $0 })
        return ["item": item.json]
    }

    /// params: id. Only the app that put the file in may delete it (or an app with `mediaManage`).
    func delete(params: [String: Any], appID: String, manage: Bool = false) throws -> [String: Any] {
        let item = try find(params)
        try requireOwner(item, appID: appID, manage: manage)
        let remaining = items.filter { $0.id != item.id }
        try save(remaining)
        if let existing = try? loadCollections() {
            let trimmed = existing.map {
                var collection = $0
                collection.itemIDs.remove(item.id)
                return collection
            }
            try? saveCollections(trimmed)
            collections = trimmed
        }
        try? manager.removeItem(at: fileURL(for: item))
        try? manager.removeItem(at: thumbURL(for: item))
        if self === Self.shared {
            NotificationCenter.default.post(name: .orcMediaLibraryChanged, object: nil)
        }
        return ["ok": true]
    }

    /// Small Library previews can be produced without loading the original file into the web view.
    func thumbnail(id: String, fetchLink: Bool) async throws -> [String: Any] {
        let item = try find(["id": id])
        if item.kind == "link" {
            if item.thumbMime != nil { return try get(params: ["id": id]) }
            guard fetchLink, let address = item.url,
                  let preview = try? await Self.linkPreview(params: ["url": address]),
                  let dataURL = preview["thumbnail"] as? String,
                  let current = try? find(["id": id]), current.url == address else { return [:] }
            if current.thumbMime != nil { return try get(params: ["id": id]) }
            let result = try update(params: ["id": id, "thumbnail": dataURL], appID: CoreMiniApps.mediaID, manage: true)
            return ["item": result["item"] ?? current.json, "dataURL": dataURL]
        }
        let request = QLThumbnailGenerator.Request(fileAt: fileURL(for: item), size: CGSize(width: 480, height: 480),
                                                   scale: 1, representationTypes: .thumbnail)
        guard let preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request),
              let png = NSBitmapImageRep(cgImage: preview.cgImage).representation(using: .png, properties: [:]) else { return [:] }
        return ["dataURL": "data:image/png;base64,\(png.base64EncodedString())"]
    }

    // MARK: Collections

    func listCollections(params: [String: Any]) throws -> [String: Any] {
        var result = try loadCollections()
        if let id = params["itemId"] {
            let item = try find(["id": id])
            result = result.filter { $0.itemIDs.contains(item.id) }
        }
        return ["collections": result.map(collectionJSON)]
    }

    private func collectionJSON(_ collection: Collection) -> [String: Any] {
        // Up to four newest pictures (images, or links that have a preview) for the group's cover.
        let covers = items.filter { collection.itemIDs.contains($0.id) && ($0.kind == "image" || $0.thumbMime != nil) }
            .sorted { $0.createdAt > $1.createdAt }.prefix(4).map(\.id)
        var row: [String: Any] = ["id": collection.id, "name": collection.name, "count": collection.itemIDs.count, "covers": Array(covers)]
        if let tint = collection.tint { row["tint"] = tint }
        return row
    }

    func createCollection(params: [String: Any]) throws -> [String: Any] {
        var all = try loadCollections()
        let name = try collectionName(params["name"], in: all)
        let new = Collection(id: UUID().uuidString.lowercased(), name: name, itemIDs: [], tint: try collectionTint(params["tint"]))
        all.append(new)
        try saveCollections(all)
        return ["collection": collectionJSON(new)]
    }

    func renameCollection(params: [String: Any]) throws -> [String: Any] {
        var all = try loadCollections()
        let index = try collectionIndex(params["id"], in: all)
        // name and tint are both optional, but at least one must be given.
        guard params["name"] != nil || params["tint"] != nil else {
            throw LibraryError(code: "invalid_parameters", message: "Pass a name or a tint.")
        }
        if params["name"] != nil { all[index].name = try collectionName(params["name"], in: all, excluding: all[index].id) }
        if params["tint"] != nil { all[index].tint = try collectionTint(params["tint"]) }
        try saveCollections(all)
        return ["collection": collectionJSON(all[index])]
    }

    func deleteCollection(params: [String: Any]) throws -> [String: Any] {
        var all = try loadCollections()
        let index = try collectionIndex(params["id"], in: all)
        all.remove(at: index)
        try saveCollections(all)
        return ["ok": true]
    }

    func setMembership(params: [String: Any]) throws -> [String: Any] {
        var all = try loadCollections()
        let index = try collectionIndex(params["id"], in: all)
        let ids = (params["itemIds"] as? [String]) ?? (params["itemId"] as? String).map { [$0] } ?? []
        guard !ids.isEmpty, ids.count <= 500, let included = params["included"] as? Bool else {
            throw LibraryError(code: "invalid_parameters", message: "Pass itemId (or itemIds) and a Boolean included value.")
        }
        var changed = false
        for id in ids {
            let item = try find(["id": id])
            if all[index].itemIDs.contains(item.id) != included {
                if included { all[index].itemIDs.insert(item.id) } else { all[index].itemIDs.remove(item.id) }
                changed = true
            }
        }
        if changed { try saveCollections(all) }
        return ["collection": collectionJSON(all[index])]
    }

    private func collectionIndex(_ id: Any?, in all: [Collection]) throws -> Int {
        guard let id = id as? String, let index = all.firstIndex(where: { $0.id == id }) else {
            throw LibraryError(code: "not_found", message: "No such media collection.")
        }
        return index
    }

    private func collectionTint(_ raw: Any?) throws -> String? {
        if raw == nil || raw is NSNull { return nil }
        guard let tint = raw as? String, Self.collectionTints.contains(tint) else {
            throw LibraryError(code: "invalid_parameters", message: "Use one of: \(Self.collectionTints.sorted().joined(separator: ", ")).")
        }
        return tint
    }

    private func collectionName(_ raw: Any?, in all: [Collection], excluding id: String? = nil) throws -> String {
        guard let name = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.count <= 80, name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw LibraryError(code: "invalid_parameters", message: "Use a collection name of 1–80 characters on a single line.")
        }
        guard !all.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw LibraryError(code: "already_exists", message: "A collection with this name already exists.")
        }
        return name
    }

    private func loadCollections() throws -> [Collection] {
        try load()
        if let collections { return collections }
        let saved: [Collection]
        do {
            saved = try JSONDecoder().decode([Collection].self, from: Data(contentsOf: collectionsURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            collections = []
            return []
        }
        // The item index is authoritative. Older Orc versions may have deleted files independently.
        let itemIDs = Set(items.map(\.id))
        let current = saved.map {
            var collection = $0
            collection.itemIDs.formIntersection(itemIDs)
            return collection
        }
        collections = current
        return current
    }

    private func saveCollections(_ next: [Collection]) throws {
        try JSONEncoder().encode(next).write(to: collectionsURL, options: .atomic)
        collections = next
    }

    // MARK: Storage

    private func duplicate(at index: Int, adding tags: [String]) throws -> [String: Any] {
        var existing = items[index]
        let merged = Self.cleanTags(existing.tags + tags)
        if merged != existing.tags {
            existing.tags = merged
            var next = items
            next[index] = existing
            try save(next)
        }
        return ["item": existing.json, "duplicate": true]
    }

    /// One item and its file on disk, for `orc.media.publicUrl` (MediaShareServer).
    func itemAndFile(id: String) throws -> (MediaItem, URL) {
        let item = try find(["id": id])
        return (item, fileURL(for: item))
    }

    private func find(_ params: [String: Any]) throws -> MediaItem {
        try load()
        guard let id = params["id"] as? String, let item = items.first(where: { $0.id == id }) else {
            throw LibraryError(code: "not_found", message: "No such file in the media library.")
        }
        return item
    }

    private func requireOwner(_ item: MediaItem, appID: String, manage: Bool) throws {
        guard manage || item.app == appID else {
            throw LibraryError(code: "permission_denied", message: "Only the app that added this file can change or delete it.")
        }
    }

    private func load() throws {
        guard !loaded else { return }
        try manager.createDirectory(at: filesURL, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let decoded = try? decoder.decode([MediaItem].self, from: data) else {
                // Never overwrite an index that cannot be read: move it aside and rebuild from what is on disk.
                try? manager.moveItem(at: indexURL, to: root.appendingPathComponent("index.unreadable-\(Int(Date().timeIntervalSince1970)).json"))
                items = []
                loaded = true
                return
            }
            items = decoded.filter { manager.fileExists(atPath: fileURL(for: $0).path) }
        }
        loaded = true
    }

    private func save(_ next: [MediaItem]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(next).write(to: indexURL, options: .atomic)
        items = next
    }

    // MARK: Helpers

    static func decode(_ source: String, mime: String?) throws -> (Data, String) {
        var payload = source
        var resolved = mime?.lowercased()
        if source.hasPrefix("data:") {
            guard let comma = source.firstIndex(of: ",") else {
                throw LibraryError(code: "invalid_parameters", message: "The data: URL has no content.")
            }
            let header = source[source.index(source.startIndex, offsetBy: 5)..<comma]
            guard header.hasSuffix(";base64") else {
                throw LibraryError(code: "invalid_parameters", message: "Only base64 data: URLs are accepted.")
            }
            let declared = String(header.dropLast(";base64".count))
            if !declared.isEmpty, resolved == nil { resolved = declared.lowercased() }
            payload = String(source[source.index(after: comma)...])
        }
        guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) else {
            throw LibraryError(code: "invalid_parameters", message: "The data is not valid base64.")
        }
        let final = resolved.flatMap { $0.range(of: #"^[a-z0-9.+-]+/[a-z0-9.+-]+$"#, options: .regularExpression) != nil ? $0 : nil }
        return (data, final ?? "application/octet-stream")
    }

    static let linkMime = "application/x-orc-link"

    static func cleanNote(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(maxNoteLength))
    }

    /// Only absolute http(s) addresses with a host are accepted as links.
    static func cleanURL(_ value: Any?) throws -> String {
        let raw = (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 2048, raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw LibraryError(code: "invalid_parameters", message: "Use a full web address that starts with http:// or https://.")
        }
        return url.absoluteString
    }

    static func jsonString(_ text: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [text], options: []))
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    static func decodeThumbnail(_ source: String) throws -> (Data, String) {
        let (bytes, mime) = try decode(source, mime: nil)
        guard mime.hasPrefix("image/"), !bytes.isEmpty else {
            throw LibraryError(code: "invalid_parameters", message: "The thumbnail must be an image data: URL.")
        }
        guard bytes.count <= maxThumbBytes else {
            throw LibraryError(code: "too_large", message: "Thumbnails over \(maxThumbBytes / 1_048_576) MB are not accepted.")
        }
        return (bytes, mime)
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func mime(forExtension ext: String) -> String {
        let known = ["mkv": "video/x-matroska", "m4a": "audio/mp4", "flac": "audio/flac", "opus": "audio/ogg", "webm": "video/webm"]
        if let mime = known[ext] { return mime }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    static func kind(of mime: String) -> String {
        for kind in ["image", "video", "audio"] where mime.hasPrefix(kind + "/") { return kind }
        return "file"
    }

    static func cleanTags(_ value: Any?) -> [String] {
        let raw = (value as? [String]) ?? []
        var seen = Set<String>()
        var result: [String] = []
        for tag in raw {
            let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, clean.count <= 40, seen.insert(clean).inserted else { continue }
            result.append(clean)
            if result.count == maxTags { break }
        }
        return result
    }

    private static let extensions: [String: String] = [
        "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "image/svg+xml": "svg",
        "image/heic": "heic", "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm",
        "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/wav": "wav", "audio/ogg": "ogg", "application/pdf": "pdf",
        "text/plain": "txt", "application/json": "json",
    ]

    static func cleanName(_ name: String?, mime: String) -> String {
        let base = (name ?? "").components(separatedBy: CharacterSet(charactersIn: "/\\:\0")).last ?? ""
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(trimmed.prefix(120))
        if !limited.isEmpty, limited != ".", limited != ".." { return limited }
        return "file" + (extensions[mime].map { "." + $0 } ?? "")
    }

    /// File name on disk: the id plus a safe extension from the item name or mime type.
    static func storedName(for item: MediaItem) -> String {
        if let ext = item.storageExtension {
            return ext.range(of: #"^[a-z0-9]{1,8}$"#, options: .regularExpression) != nil ? "\(item.id).\(ext)" : item.id
        }
        let fromName = (item.name as NSString).pathExtension.lowercased()
        let safe = fromName.range(of: #"^[a-z0-9]{1,8}$"#, options: .regularExpression) != nil ? fromName : extensions[item.mime]
        return safe.map { "\(item.id).\($0)" } ?? item.id
    }
}

// MARK: Link previews

extension MediaLibrary {
    /// params: url. Reads the page for its title and picture (Open Graph, then Twitter card, then the `<title>`), so the
    /// Library can offer them when the user adds a link. Returns {url, title?, site?, thumbnail? (data: URL)}.
    /// Never fails because of the picture: a page without one just has no `thumbnail`.
    static func linkPreview(params: [String: Any]) async throws -> [String: Any] {
        let address = try cleanURL(params["url"])
        guard let url = URL(string: address), isPublicHost(url.host ?? "") else {
            throw LibraryError(code: "invalid_parameters", message: "Only public web addresses can be previewed.")
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,image/*;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await fetchCapped(request, limit: 600 * 1024) } catch {
            throw LibraryError(code: "fetch_failed", message: "Could not open this address: \(error.localizedDescription)")
        }
        let finalURL = response.url ?? url
        let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        var result: [String: Any] = ["url": finalURL.absoluteString]
        if contentType.hasPrefix("image/") {
            if data.count <= maxThumbBytes {
                result["thumbnail"] = "data:\(contentType.split(separator: ";").first.map(String.init) ?? "image/png");base64,\(data.base64EncodedString())"
            }
            result["title"] = finalURL.lastPathComponent
            return result
        }
        let html = String(decoding: data, as: UTF8.self)
        let metas = htmlMetaTags(html)
        let title = (metas["og:title"] ?? metas["twitter:title"] ?? htmlTitle(html)).map(decodeEntities)
        if let title, !title.isEmpty { result["title"] = String(title.prefix(120)) }
        if let site = metas["og:site_name"] { result["site"] = decodeEntities(site) }
        let picture = metas["og:image"] ?? metas["og:image:url"] ?? metas["twitter:image"] ?? metas["twitter:image:src"]
        if let picture, let imageURL = URL(string: decodeEntities(picture), relativeTo: finalURL)?.absoluteURL,
           ["http", "https"].contains(imageURL.scheme?.lowercased() ?? ""), isPublicHost(imageURL.host ?? "") {
            var imageRequest = URLRequest(url: imageURL, timeoutInterval: 8)
            imageRequest.setValue("image/*", forHTTPHeaderField: "Accept")
            if let (bytes, reply) = try? await fetchCapped(imageRequest, limit: maxThumbBytes),
               let type = (reply as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased().split(separator: ";").first.map(String.init),
               type.hasPrefix("image/"), !bytes.isEmpty {
                result["thumbnail"] = "data:\(type);base64,\(bytes.base64EncodedString())"
            }
        }
        return result
    }

    private static func fetchCapped(_ request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
        let (stream, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LibraryError(code: "fetch_failed", message: "The site answered with status \(http.statusCode).")
        }
        var data = Data()
        for try await byte in stream {
            data.append(byte)
            if data.count >= limit { break }
        }
        return (data, response)
    }

    /// Refuses loopback, link-local and private-network hosts, so a page cannot be used to probe the local network.
    static func isPublicHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h.isEmpty || h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h == "::1" || h.hasPrefix("[") { return false }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 10 || parts[0] == 127 || parts[0] == 0 { return false }
            if parts[0] == 169 && parts[1] == 254 { return false }
            if parts[0] == 192 && parts[1] == 168 { return false }
            if parts[0] == 172 && (16...31).contains(parts[1]) { return false }
        }
        return true
    }

    static func htmlTitle(_ html: String) -> String? {
        guard let match = html.range(of: #"<title[^>]*>([\s\S]*?)</title>"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let inner = html[match].replacingOccurrences(of: #"</?title[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        let text = inner.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    /// `property`/`name` to `content` of every `<meta>` tag (the first one wins).
    static func htmlMetaTags(_ html: String) -> [String: String] {
        var result: [String: String] = [:]
        var search = html.startIndex..<html.endIndex
        while let tag = html.range(of: #"<meta\b[^>]*>"#, options: [.regularExpression, .caseInsensitive], range: search) {
            search = tag.upperBound..<html.endIndex
            let text = String(html[tag])
            guard let key = attribute("property", in: text) ?? attribute("name", in: text),
                  let content = attribute("content", in: text), !content.isEmpty else { continue }
            let lower = key.lowercased()
            if result[lower] == nil { result[lower] = content }
        }
        return result
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = #"\b"# + name + #"\s*=\s*("([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in [2, 3] {
            if let range = Range(match.range(at: group), in: tag) { return String(tag[range]) }
        }
        return nil
    }

    static func decodeEntities(_ text: String) -> String {
        var out = text
        for (entity, value) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] {
            out = out.replacingOccurrences(of: entity, with: value)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
