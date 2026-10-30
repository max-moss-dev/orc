import AppKit

/// The icon macOS shows for an app, as a PNG data URL a mini app can put in an `<img>`.
@MainActor
enum AppIconService {
    private static var cache: [String: String] = [:]

    /// Finds the app by process id, bundle identifier or path (a path inside an `.app` resolves to that bundle).
    static func dataURL(pid: Int?, bundleIdentifier: String?, path: String?, size: Int) -> String? {
        let size = min(256, max(16, size))
        guard let source = source(pid: pid, bundleIdentifier: bundleIdentifier, path: path) else { return nil }
        // Keyed by where the icon comes from, never by the image object: objects are freed and their identity reused,
        // which would hand one app another app's icon.
        let key = "\(source.key)@\(size)"
        if let cached = cache[key] { return cached }
        guard let png = render(source.image(), size: size) else { return nil }
        let value = "data:image/png;base64," + png.base64EncodedString()
        cache[key] = value
        return value
    }

    private static func source(pid: Int?, bundleIdentifier: String?, path: String?) -> (key: String, image: () -> NSImage?)? {
        if let pid, let running = NSRunningApplication(processIdentifier: pid_t(pid)) {
            if let url = running.bundleURL { return ("file:" + url.path, { NSWorkspace.shared.icon(forFile: url.path) }) }
            if running.icon != nil { return ("pid:\(pid)", { running.icon }) }
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return ("file:" + url.path, { NSWorkspace.shared.icon(forFile: url.path) })
        }
        if let path, !path.isEmpty {
            let bundle = path.range(of: ".app", options: .literal).map { String(path[..<$0.upperBound]) } ?? path
            if FileManager.default.fileExists(atPath: bundle) { return ("file:" + bundle, { NSWorkspace.shared.icon(forFile: bundle) }) }
        }
        return nil
    }

    /// Draws into a bitmap of exact pixel size, so the result does not depend on any window or screen.
    private static func render(_ icon: NSImage?, size: Int) -> Data? {
        guard let icon, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                   bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
