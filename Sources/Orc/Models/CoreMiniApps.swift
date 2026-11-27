import Foundation

enum CoreMiniApps {
    static let mediaID = "media-library"
    static let reservedRuntimeIDs: Set<String> = ["chat", mediaID]

    static func mediaFolder(in resources: URL?) -> URL? {
        let folder = resources?.appendingPathComponent("MiniApps", isDirectory: true)
            .appendingPathComponent(mediaID, isDirectory: true)
        guard let folder,
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) else {
            return nil
        }
        return folder
    }
}

extension MiniAppDefinition {
    var isBundledLibrary: Bool {
        guard runtimeID == CoreMiniApps.mediaID, let path = runtimeFolderPath,
              let bundleFolder = CoreMiniApps.mediaFolder(in: Bundle.main.resourceURL) else { return false }
        return path == bundleFolder.path
    }

    var isCoreApp: Bool {
        kind == "chat" || source == .builtIn || runtimeID == CoreMiniApps.mediaID
    }
}
