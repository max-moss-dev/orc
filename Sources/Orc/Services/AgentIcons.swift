import AppKit
import Foundation

/// The real icon of the app behind an island source (Claude, Codex, …), as a PNG data URL the island can draw.
@MainActor
enum AgentIcons {
    private static let bundleIDs = ["claude-code": "com.anthropic.claudefordesktop", "codex": "com.openai.codex"]
    private static var cache: [String: String?] = [:]

    /// A data URL for the source's app icon, or nil when no such app is installed.
    static func dataURL(key: String, name: String) -> String? {
        if let cached = cache[key] { return cached }
        let url = bundleIDs[key].flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            ?? ["/Applications/\(name).app", "/System/Applications/\(name).app"].map { URL(fileURLWithPath: $0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        let result = url.flatMap { dataURL(of: NSWorkspace.shared.icon(forFile: $0.path)) }
        cache[key] = result
        return result
    }

    /// Orc's own icon, for Orc's chats.
    static var orc: String? {
        if let cached = cache["orc"] { return cached }
        let result = dataURL(of: NSApp.applicationIconImage)
        cache["orc"] = result
        return result
    }

    private static func dataURL(of image: NSImage) -> String? {
        let size = 96
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]).map { "data:image/png;base64," + $0.base64EncodedString() }
    }
}
