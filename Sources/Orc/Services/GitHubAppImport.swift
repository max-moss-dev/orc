import Foundation

enum GitHubAppImport {
    typealias ImportError = ChatMiniAppArtifact.ArtifactError

    /// Only ordinary GitHub repositories are accepted. Credentials stay with the existing GitHub account.
    static func repositoryURL(_ input: String) throws -> URL {
        var path = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.lowercased().hasPrefix("https://github.com/") { path = String(path.dropFirst("https://github.com/".count)) }
        else if path.hasPrefix("git@github.com:") { path = String(path.dropFirst("git@github.com:".count)) }
        if path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix(".git") { path.removeLast(4) }
        guard path.range(of: #"\A[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+\z"#, options: .regularExpression) != nil,
              let repo = path.split(separator: "/").last, repo != ".", repo != "..",
              let url = URL(string: "https://github.com/" + path + ".git") else {
            throw ImportError.invalid("Enter owner/repository or a GitHub repository URL.")
        }
        return url
    }

    /// Validates the clone while it is still hidden from the launcher and all runtime hosts.
    static func manifest(in folder: URL) throws -> RuntimeWebAppManifest {
        let manager = FileManager.default
        var enumerationError: Error?
        let files = manager.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], errorHandler: { _, error in
            enumerationError = error
            return false
        })
        while let file = files?.nextObject() as? URL {
            if file == folder.appendingPathComponent(".git", isDirectory: true) { files?.skipDescendants(); continue }
            if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw ImportError.invalid("The app contains a symbolic link at \(file.lastPathComponent).")
            }
        }
        if let enumerationError { throw enumerationError }
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard manager.fileExists(atPath: manifestURL.path) else {
            throw ImportError.invalid("The repository needs an Orc manifest.json at its root.")
        }
        let manifest = try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.schemaVersion == 1 else { throw ImportError.invalid("This Orc build supports manifest schema version 1.") }
        let id = manifest.id.lowercased()
        guard id.range(of: #"\A[a-z0-9][a-z0-9._-]{0,127}\z"#, options: .regularExpression) != nil,
              !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ImportError.invalid("The app needs a name and a valid manifest ID.")
        }
        guard id != "chat", id != "media-library", manifest.kind != "chat", !manifest.permissions.contains(.mediaManage) else {
            throw ImportError.invalid("This app requests a built-in Orc identity or permission.")
        }
        if let minimum = manifest.minOrcVersion.flatMap(SemanticVersion.init),
           let installed = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(SemanticVersion.init), installed < minimum {
            throw ImportError.invalid("Update Orc to version \(manifest.minOrcVersion ?? "") to import this app.")
        }
        let entries = [manifest.entry.isEmpty ? "index.html" : manifest.entry] + (manifest.surfaces ?? []).compactMap(\.entry) + [manifest.backend?.entry].compactMap { $0 }
        for path in entries {
            guard ChatMiniAppArtifact.isSafeRelativePath(path),
                  (try? folder.appendingPathComponent(path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw ImportError.invalid("Missing or invalid app entry file: \(path)")
            }
        }
        if let backend = manifest.backend, !RuntimeWebAppBackend.supportedRuntimes.contains(backend.runtime) {
            throw ImportError.invalid("Unsupported backend runtime: \(backend.runtime)")
        }
        return manifest
    }

    @MainActor
    static func install(_ input: String, store: AppStore, approve: (RuntimeWebAppManifest) -> Bool) async throws -> MiniAppDefinition? {
        let url = try repositoryURL(input)
        let root = store.appsRootURL
        let staging = root.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        let token = GitHubAccountService.shared.token
        defer { try? FileManager.default.removeItem(at: staging) }
        let manifest = try await Task.detached(priority: .userInitiated) {
            _ = try AppVersionControl.git(["clone", "--no-recurse-submodules", "--", url.absoluteString, staging.path], in: root, token: token)
            return try Self.manifest(in: staging)
        }.value
        try Task.checkCancellation()
        let id = manifest.id.lowercased()
        // Re-read after the download. Another import or a local installation may have completed in the meantime.
        store.reloadRuntimeMiniApps(announceInChat: false)
        let target = root.appendingPathComponent(id, isDirectory: true)
        guard !store.allMiniApps.contains(where: { $0.runtimeID == id }), !FileManager.default.fileExists(atPath: target.path) else {
            throw ImportError.invalid("An app with the ID “\(id)” already exists.")
        }
        guard approve(manifest) else { return nil }
        try FileManager.default.moveItem(at: staging, to: target)
        store.reloadRuntimeMiniApps(announceInChat: false)
        guard let app = store.allMiniApps.first(where: { $0.runtimeID == id && $0.runtimeFolderPath == target.path }) else {
            try FileManager.default.removeItem(at: target)
            store.reloadRuntimeMiniApps(announceInChat: false)
            throw ImportError.invalid("Orc could not load the imported app.")
        }
        return app
    }
}
