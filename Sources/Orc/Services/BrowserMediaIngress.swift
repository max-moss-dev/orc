import Foundation

/// Saves from the Orc Chrome extension into the media library: a link item (address, title, small preview picture,
/// source tag) for a Pinterest pin, an Instagram post or a YouTube video, and for a pin optionally the picture itself.
/// Messages come over the same user-only Unix socket as the other browser activity (see `IslandIngress`).
///
///     {"op": "mediaGroups", "source": "browser-media"}
///     {"op": "mediaSave", "source": "browser-media", "site": "pinterest", "url": "https://www.pinterest.com/pin/1/",
///      "title": "…", "thumbnailURL": "https://i.pinimg.com/…", "imageURL": "…", "saveImage": true, "collectionId": "…"}
///
/// Only the three sites, only their own address and picture hosts, never a video file, never anything behind a login.
@MainActor
enum BrowserMediaIngress {
    static let appID = "orc-browser"
    static let sites = ["pinterest", "instagram", "youtube"]
    static let maxImageBytes = 25 * 1024 * 1024

    static func handle(op: String, message: [String: Any], library: MediaLibrary = .shared) async -> String {
        do {
            if op == "mediaGroups" {
                let groups = (try library.listCollections(params: [:])["collections"] as? [[String: Any]]) ?? []
                let slim = groups.map { group in
                    ["id": group["id"] ?? "", "name": group["name"] ?? "", "tint": group["tint"] ?? ""] as [String: Any]
                }
                return IslandIngress.reply(["groups": slim])
            }
            return IslandIngress.reply(try await save(message, library: library))
        } catch let error as MediaLibrary.LibraryError {
            return IslandIngress.reply(error: error.message)
        } catch {
            return IslandIngress.reply(error: error.localizedDescription)
        }
    }

    private static func save(_ message: [String: Any], library: MediaLibrary) async throws -> [String: Any] {
        let invalid = { (text: String) in MediaLibrary.LibraryError(code: "invalid_parameters", message: text) }
        guard let site = message["site"] as? String, sites.contains(site) else { throw invalid("Unknown site.") }
        let address = try MediaLibrary.cleanURL(message["url"])
        guard let page = URL(string: address), pageHostAllowed(site: site, host: page.host ?? "") else {
            throw invalid("This address does not belong to \(site).")
        }
        var title = (message["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var thumbnail: String?
        if let raw = message["thumbnailURL"] as? String, let url = allowedImageURL(raw),
           let (bytes, mime) = try? await fetchImage(url, limit: MediaLibrary.maxThumbBytes) {
            thumbnail = "data:\(mime);base64,\(bytes.base64EncodedString())"
        }
        // Pinterest and YouTube serve their public page card without a login. Instagram does not, so it gets no fallback.
        if (thumbnail == nil || title.isEmpty), site != "instagram",
           let preview = try? await MediaLibrary.linkPreview(params: ["url": address]) {
            if thumbnail == nil { thumbnail = preview["thumbnail"] as? String }
            if title.isEmpty { title = preview["title"] as? String ?? "" }
        }
        var link: [String: Any] = ["url": address, "title": title, "tags": [site, "link"]]
        if let thumbnail { link["thumbnail"] = thumbnail }
        if let note = message["note"] as? String { link["note"] = note }
        let added = try library.addLink(params: link, appID: appID)
        var ids: [String] = []
        if let id = (added["item"] as? [String: Any])?["id"] as? String { ids.append(id) }
        var reply: [String: Any] = ["duplicate": added["duplicate"] as? Bool ?? false, "imageSaved": false]

        if site == "pinterest", message["saveImage"] as? Bool == true, let raw = message["imageURL"] as? String,
           let url = allowedImageURL(raw) {
            var candidates = [url]
            if let original = pinOriginal(url) { candidates.insert(original, at: 0) }
            for candidate in candidates {
                guard let (bytes, mime) = try? await fetchImage(candidate, limit: maxImageBytes) else { continue }
                let name = title.isEmpty ? "Pinterest pin" : title
                let put = try library.put(params: ["data": "data:\(mime);base64,\(bytes.base64EncodedString())",
                                                   "name": "\(name).\(pathExtension(mime))", "tags": ["pinterest", "image"],
                                                   "note": address], appID: appID)
                if let id = (put["item"] as? [String: Any])?["id"] as? String { ids.append(id) }
                reply["imageSaved"] = true
                break
            }
        }
        if let group = message["collectionId"] as? String, !group.isEmpty {
            _ = try library.setMembership(params: ["id": group, "itemIds": ids, "included": true])
        }
        reply["ids"] = ids
        return reply
    }

    // MARK: Checks (pure, tested)

    static func hostMatches(_ host: String, _ domains: [String]) -> Bool {
        let h = host.lowercased()
        return domains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    static func pageHostAllowed(site: String, host: String) -> Bool {
        switch site {
        case "pinterest": return hostMatches(host, ["pinterest.com"])
        case "instagram": return hostMatches(host, ["instagram.com"])
        case "youtube": return hostMatches(host, ["youtube.com", "youtu.be"])
        default: return false
        }
    }

    /// Picture hosts of the three sites. Instagram pictures live on Meta's CDN names.
    static func imageHostAllowed(_ host: String) -> Bool {
        hostMatches(host, ["pinimg.com", "ytimg.com", "cdninstagram.com", "fbcdn.net"])
    }

    static func allowedImageURL(_ raw: String) -> URL? {
        guard raw.count <= 2048, let url = URL(string: raw), url.scheme?.lowercased() == "https",
              imageHostAllowed(url.host ?? "") else { return nil }
        return url
    }

    /// `https://i.pinimg.com/736x/ab/cd/x.jpg` -> `https://i.pinimg.com/originals/ab/cd/x.jpg`.
    static func pinOriginal(_ url: URL) -> URL? {
        guard hostMatches(url.host ?? "", ["pinimg.com"]) else { return nil }
        var parts = url.path.split(separator: "/").map(String.init)
        guard let first = parts.first, first != "originals",
              first.range(of: #"^\d+x(\d+)?$"#, options: .regularExpression) != nil else { return nil }
        parts[0] = "originals"
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = "/" + parts.joined(separator: "/")
        components?.query = nil
        return components?.url
    }

    private static func pathExtension(_ mime: String) -> String {
        switch mime {
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        default: return "jpg"
        }
    }

    private static func fetchImage(_ url: URL, limit: Int) async throws -> (Data, String) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (stream, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              imageHostAllowed(response.url?.host ?? ""),
              let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased().split(separator: ";").first.map(String.init),
              type.hasPrefix("image/") else {
            throw MediaLibrary.LibraryError(code: "fetch_failed", message: "The picture could not be loaded.")
        }
        var data = Data()
        for try await byte in stream {
            data.append(byte)
            if data.count > limit { throw MediaLibrary.LibraryError(code: "too_large", message: "The picture is too large.") }
        }
        guard !data.isEmpty else { throw MediaLibrary.LibraryError(code: "fetch_failed", message: "The picture is empty.") }
        return (data, type)
    }
}
