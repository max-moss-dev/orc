import Foundation

/// A place on a device where an app can show something. Devices are `DeliveryTarget`s (where the app runs at all);
/// surfaces are the zones inside a device. `main` is the app's own screen and exists on every device.
/// See docs/surfaces.md for the full model and the zones planned next.
enum SurfaceZone: String, Codable, CaseIterable, Sendable {
    /// The app's own screen: a tab of the Orc window on the Mac, the full screen on a phone.
    case main
    /// Glanceable live status around the camera: the notch on the Mac now, the Dynamic Island on iPhone later.
    case island

    /// One line for Settings.
    var blurb: String {
        switch self {
        case .main: "The app's own screen: a tab in Orc, the full screen on a phone."
        case .island: "Live status around the camera: the notch on a Mac, the Dynamic Island on an iPhone."
        }
    }

    /// What Orc offers for this zone on a device today.
    func support(on device: DeliveryTarget) -> SurfaceSupport {
        switch (self, device) {
        case (.main, .windows): .planned
        case (.main, _): .supported
        case (.island, .mac): .supported
        case (.island, .ios), (.island, .android): .planned
        case (.island, _): .none
        }
    }
}

enum SurfaceSupport: String, Codable, Equatable, Sendable {
    case supported
    /// Part of the model and allowed in manifests, not shown by any Orc build yet.
    case planned
    /// The device has no such zone.
    case none
}

/// One zone an app declares in its manifest. Declaring the zone is what lets the app use it.
///
///     "surfaces": [
///       { "zone": "island", "entry": "island.html", "devices": ["mac"] },
///       { "zone": "main", "entry": "phone.html", "devices": ["ios", "android"] }
///     ]
///
/// `zone` stays a string so a manifest written for a newer Orc (with zones this build does not know) still round-trips.
struct AppSurface: Codable, Equatable, Sendable {
    var zone: String
    /// The page for this zone. Nil: the zone shows native content the app sends with `orc.surface(zone).update(...)`,
    /// and for `main` the manifest's own entry.
    var entry: String?
    /// Devices this surface is for. Nil: every device in the manifest's `targets`.
    var devices: [String]?

    var knownZone: SurfaceZone? { SurfaceZone(rawValue: zone) }

    func applies(to device: DeliveryTarget) -> Bool {
        devices.map { $0.contains(device.rawValue) } ?? true
    }
}

extension RuntimeWebAppManifest {
    /// The surface the app declares for a zone on a device, if the app runs on that device at all.
    /// `main` always exists: without a declaration it uses the manifest's entry.
    func surface(_ zone: SurfaceZone, on device: DeliveryTarget = .mac) -> AppSurface? {
        guard targets.contains(device) else { return nil }
        let declared = (surfaces ?? []).last { $0.knownZone == zone && $0.applies(to: device) }
        if zone == .main { return declared ?? AppSurface(zone: SurfaceZone.main.rawValue, entry: entry) }
        return declared
    }

    /// The page file for a zone on a device; nil when the zone has no page of its own.
    func entry(for zone: SurfaceZone, on device: DeliveryTarget = .mac) -> String? {
        let surface = surface(zone, on: device)
        return zone == .main ? (surface?.entry ?? entry) : surface?.entry
    }

    /// Every zone the app has on a device, with what Orc can show there now. Used by `orc.surfaces.list()`.
    func surfaceList(on device: DeliveryTarget) -> [[String: Any]] {
        SurfaceZone.allCases.compactMap { zone in
            guard surface(zone, on: device) != nil else { return nil }
            return ["zone": zone.rawValue, "entry": entry(for: zone, on: device) as Any? ?? NSNull(),
                    "support": zone.support(on: device).rawValue]
        }
    }

    /// Where the app is presented, for menus: one row per zone with the devices it is on. Empty when the app has no zone
    /// besides its main page, since there is nothing to tell then.
    func zoneSummary() -> [(zone: String, icon: String, devices: String)] {
        let extra = (surfaces ?? []).filter { $0.knownZone != .main }
        guard !extra.isEmpty else { return [] }
        func devices(_ surface: AppSurface?) -> String {
            targets.filter { surface?.applies(to: $0) ?? true }.map(\.title).joined(separator: ", ")
        }
        var rows = [(zone: SurfaceZone.main.title, icon: SurfaceZone.main.icon, devices: devices((surfaces ?? []).last { $0.knownZone == .main }))]
        for surface in extra {
            let zone = surface.knownZone
            rows.append((zone?.title ?? surface.zone.capitalized, zone?.icon ?? "square.dashed", devices(surface)))
        }
        return rows
    }

    /// Lenient: unknown devices are dropped from a surface, surfaces with an unsafe entry are dropped.
    static func normalizedSurfaces(_ surfaces: [AppSurface]?) -> [AppSurface]? {
        guard let surfaces else { return nil }
        let known = Set(DeliveryTarget.allCases.map(\.rawValue))
        let cleaned = surfaces.compactMap { surface -> AppSurface? in
            var copy = surface
            copy.zone = surface.zone.trimmingCharacters(in: .whitespaces)
            guard !copy.zone.isEmpty else { return nil }
            if let entry = surface.entry, !ChatMiniAppArtifact.isSafeRelativePath(entry) { return nil }
            copy.devices = surface.devices?.filter(known.contains)
            return copy
        }
        return cleaned.isEmpty ? nil : cleaned
    }
}

/// What an app shows in the island when it has no page of its own there, or while the island is closed.
/// Sent with `orc.island.update({...})`; every field is optional and long text is cut.
struct IslandContent: Equatable, Sendable {
    struct Action: Equatable, Sendable {
        var id: String
        var title: String
        var icon: String?
        /// Opens the app in Orc before the page gets the action, for actions such as "Open to-do".
        var opens = false
    }

    /// How the closed island draws the activity. Unknown names fall back to `status`.
    enum Style: String, Sendable {
        /// Icon left of the camera; trailing text and/or a progress ring right of it.
        case status
        /// Playback: artwork left of the camera, a moving equalizer right of it (still while paused), no ring.
        case media
    }

    /// How much the activity asks of the user. Unknown names fall back to `live`.
    enum Level: String, Sendable {
        /// Background info: in the open island, never pushed into the closed one ahead of something live.
        case ambient
        /// A completed session available in the open island.
        case history
        /// Something running (playback, a timer, a build). The default.
        case live
        /// Waits for the user (a question, a finished job, an approval): goes to the Waiting page, takes the closed
        /// island and opens it briefly when it arrives.
        case attention
    }

    enum Status: String, Sendable {
        case information, success, warning, error

        var tint: String? {
            switch self {
            case .information: nil
            case .success: "#65E89A"
            case .warning: "#FFAA54"
            case .error: "#FF7379"
            }
        }

        var icon: String? {
            switch self {
            case .information: nil
            case .success: "checkmark.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.circle.fill"
            }
        }
    }

    var status: Status?
    var sessionDestination: AgentSessionDestination?
    var browserURL: URL?

    var displayStatus: Status {
        if let status { return status }
        if progress == 1 || icon?.hasPrefix("checkmark") == true { return .success }
        if icon?.hasPrefix("xmark.circle") == true { return .error }
        if level == .attention || icon?.hasPrefix("exclamationmark.triangle") == true { return .warning }
        return .information
    }

    var displayTint: String? { displayStatus.tint ?? tint }
    var displayIcon: String? { displayStatus.icon ?? icon }

    var style: Style = .status
    var level: Level = .live
    /// Updates this activity without opening the banner or playing an arrival cue.
    var quiet = false
    /// SF Symbol shown in the left ear; nil shows the app's own icon.
    var icon: String?
    /// Artwork for `media` (an https URL or a data:image URL); shown instead of the icon.
    var image: String?
    /// Whether the process runs now. False is paused: the equalizer stops for `media`, and the island leaves paused
    /// processes out unless the user keeps them (Settings in the island → Paused). Nil counts as running.
    var playing: Bool?
    /// Live time drawn by Orc each second, so the page need not send it: counts down to `endsAt`, or up from
    /// `startedAt` (both in ms since 1970). Takes the place of `trailing` while set.
    var endsAt: Date?
    var startedAt: Date?
    /// Identifies timers that supply their own formatted value instead of a timestamp.
    var timer = false
    /// Length in seconds (a song, a video): with `progress`, the card shows the time played and the time left.
    var duration: Double?
    var title: String
    var subtitle: String?
    /// Short text in the right ear, such as "3:42" or "12%".
    var trailing: String?
    /// 0...1; drawn as a ring in the right ear (when there is no trailing text) and a bar when open.
    var progress: Double?
    /// "#RRGGBB" accent for the icon and progress.
    var tint: String?
    var actions: [Action]
    /// An alarm (only with level `attention`): the island opens and stays open, glowing, until the activity ends or
    /// the user acts on it. For things that must not be missed, such as a scheduled task starting now.
    var alarm = false
    /// The whole text behind `subtitle` (an agent's final reply), read in its own window.
    var fullText: String?
    /// What the agent asked at the end of its turn, and the answers it offered (the buttons of its `wrap_up`).
    var replyQuestion: String?
    var replyOptions: [String] = []
    /// The row is open in the overview, showing `fullText` and a field to answer.
    var expanded = false

    init(icon: String? = nil, title: String = "", subtitle: String? = nil, trailing: String? = nil,
         progress: Double? = nil, tint: String? = nil, actions: [Action] = []) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
        self.progress = progress
        self.tint = tint
        self.actions = actions
    }

    /// Reads the bridge parameters. Throws when there is nothing to show.
    init(params: [String: Any]) throws {
        func text(_ key: String, _ limit: Int) -> String? {
            guard let value = params[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(limit))
        }
        style = text("style", 20).flatMap(Style.init(rawValue:)) ?? .status
        level = text("level", 20).flatMap(Level.init(rawValue:)) ?? .live
        icon = text("icon", 60)
        status = text("status", 20).flatMap(Status.init(rawValue:))
        // Cutting an image would break it, so one that is too long is dropped whole.
        image = (params["image"] as? String).flatMap { $0.count <= Self.maxImageLength ? Self.safeImage($0) : nil }
        playing = params["playing"] as? Bool
        func date(_ key: String) -> Date? {
            guard let ms = (params[key] as? NSNumber)?.doubleValue, ms.isFinite, ms > 0 else { return nil }
            return Date(timeIntervalSince1970: ms / 1000)
        }
        duration = (params["duration"] as? NSNumber).map(\.doubleValue).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        endsAt = date("endsAt")
        startedAt = endsAt == nil ? date("startedAt") : nil
        timer = params["timer"] as? Bool == true
        title = text("title", 80) ?? ""
        subtitle = text("subtitle", 160)
        trailing = text("trailing", 12)
        progress = (params["progress"] as? NSNumber).map { min(max($0.doubleValue, 0), 1) }
        alarm = params["alarm"] as? Bool == true && level == .attention
        tint = text("tint", 9).flatMap { $0.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil ? $0 : nil }
        actions = ((params["actions"] as? [[String: Any]]) ?? []).prefix(3).compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty, let title = item["title"] as? String, !title.isEmpty else { return nil }
            return Action(id: String(id.prefix(40)), title: String(title.prefix(24)), icon: (item["icon"] as? String).map { String($0.prefix(60)) },
                          opens: item["open"] as? Bool ?? false)
        }
        guard !title.isEmpty || trailing != nil || progress != nil || icon != nil || image != nil || endsAt != nil || startedAt != nil else {
            throw RuntimeBridgeDispatcher.BridgeError(code: "invalid_parameters", message: "Island content needs a title, trailing text, progress or icon")
        }
    }
}

extension IslandContent {
    /// Which of an app's activities a call is about: `id` in `update`/`end`, "main" when left out, so an app with one
    /// activity never names it.
    static func key(from params: [String: Any]) -> String {
        guard let raw = params["id"] as? String else { return "main" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "main" : String(trimmed.prefix(60))
    }

    /// Long enough for a small JPEG or PNG thumbnail as a data URL.
    static let maxImageLength = 300_000

    /// Keeps https URLs and data URLs of common bitmap types; anything else (file paths, http, SVG) is dropped.
    static func safeImage(_ value: String) -> String? {
        if value.hasPrefix("https://"), URL(string: value) != nil { return value }
        for type in ["png", "jpeg", "jpg", "gif", "webp"] where value.hasPrefix("data:image/\(type);base64,") { return value }
        return nil
    }

    /// The text for the right ear and the card at `now`: the live time when `endsAt` or `startedAt` is set, else `trailing`.
    func trailingText(at now: Date) -> String? {
        if let endsAt { return Self.clock(max(0, endsAt.timeIntervalSince(now))) }
        if let startedAt { return Self.clock(max(0, now.timeIntervalSince(startedAt)), roundingUp: false) }
        return trailing
    }

    /// Whether the right side changes by itself each second.
    var ticks: Bool { endsAt != nil || startedAt != nil }

    /// "4:05" under an hour, "1:02:03" from an hour on. A countdown rounds up, so it shows 0:00 only at the end;
    /// a count-up rounds down, so it shows 0:01 only after a full second.
    static func clock(_ seconds: TimeInterval, roundingUp: Bool = true) -> String {
        let total = Int(seconds.rounded(roundingUp ? .up : .down))
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
