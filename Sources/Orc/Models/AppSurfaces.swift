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

    /// SF Symbol shown in the left ear; nil shows the app's own icon.
    var icon: String?
    var title: String
    var subtitle: String?
    /// Short text in the right ear, such as "3:42" or "12%".
    var trailing: String?
    /// 0...1; drawn as a ring in the right ear (when there is no trailing text) and a bar when open.
    var progress: Double?
    /// "#RRGGBB" accent for the icon and progress.
    var tint: String?
    var actions: [Action]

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
        icon = text("icon", 60)
        title = text("title", 80) ?? ""
        subtitle = text("subtitle", 160)
        trailing = text("trailing", 12)
        progress = (params["progress"] as? NSNumber).map { min(max($0.doubleValue, 0), 1) }
        tint = text("tint", 9).flatMap { $0.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil ? $0 : nil }
        actions = ((params["actions"] as? [[String: Any]]) ?? []).prefix(3).compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty, let title = item["title"] as? String, !title.isEmpty else { return nil }
            return Action(id: String(id.prefix(40)), title: String(title.prefix(24)), icon: (item["icon"] as? String).map { String($0.prefix(60)) },
                          opens: item["open"] as? Bool ?? false)
        }
        guard !title.isEmpty || trailing != nil || progress != nil || icon != nil else {
            throw RuntimeBridgeDispatcher.BridgeError(code: "invalid_parameters", message: "Island content needs a title, trailing text, progress or icon")
        }
    }
}
