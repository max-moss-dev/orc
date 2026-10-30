import AppKit

/// The icon macOS shows for an app, as a PNG data URL a mini app can put in an `<img>`.
@MainActor
enum AppIconService {
    private static var cache: [String: String] = [:]

    /// Finds the app by process id, bundle identifier or path (a path inside an `.app` resolves to that bundle).
    static func dataURL(pid: Int?, bundleIdentifier: String?, path: String?, size: Int) -> String? {
        let size = min(256, max(16, size))
        guard let icon = icon(pid: pid, bundleIdentifier: bundleIdentifier, path: path) else { return nil }
        let key = "\(icon.hashValue)-\(size)"
        if let cached = cache[key] { return cached }
        let target = NSSize(width: size, height: size)
        let image = NSImage(size: target)
        image.lockFocus()
        icon.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .copy, fraction: 1)
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        let value = "data:image/png;base64," + png.base64EncodedString()
        cache[key] = value
        return value
    }

    private static func icon(pid: Int?, bundleIdentifier: String?, path: String?) -> NSImage? {
        if let pid, let running = NSRunningApplication(processIdentifier: pid_t(pid)) {
            if let icon = running.icon { return icon }
            if let url = running.bundleURL { return NSWorkspace.shared.icon(forFile: url.path) }
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let path, !path.isEmpty {
            let bundle = path.range(of: ".app", options: .literal).map { String(path[..<$0.upperBound]) } ?? path
            if FileManager.default.fileExists(atPath: bundle) { return NSWorkspace.shared.icon(forFile: bundle) }
        }
        return nil
    }
}
