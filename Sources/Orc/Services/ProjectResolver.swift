import Foundation

struct ProjectResolution: Equatable {
    var path: String
    var reason: String
}

struct ProjectResolver {
    func resolve(input: String, settings: AppSettings) -> ProjectResolution? {
        let candidates = candidatePaths(settings: settings)
        guard !candidates.isEmpty else { return nil }

        let inputTokens = tokens(from: input)
        if let scored = candidates
            .map({ ($0, score(path: $0, inputTokens: inputTokens)) })
            .filter({ $0.1 > 0 })
            .max(by: { $0.1 < $1.1 }) {
            return ProjectResolution(
                path: scored.0,
                reason: "matched task text to \(URL(fileURLWithPath: scored.0).lastPathComponent)"
            )
        }

        if let selected = settings.selectedProjectPath, isDirectory(selected) {
            return ProjectResolution(path: selected, reason: "used last selected project")
        }

        if let first = settings.projectPaths.first(where: isDirectory) {
            return ProjectResolution(path: first, reason: "used first saved project")
        }

        return ProjectResolution(path: candidates[0], reason: "used nearest available project")
    }

    func candidatePaths(settings: AppSettings) -> [String] {
        var paths: [String] = []

        paths.append(contentsOf: settings.projectPaths)
        if let selected = settings.selectedProjectPath {
            paths.append(selected)
        }
        paths.append(contentsOf: bundleWorkspaceCandidates())
        paths.append(contentsOf: commonProjectCandidates())

        var seen = Set<String>()
        return paths
            .map { NSString(string: $0).expandingTildeInPath }
            .filter(isDirectory)
            .filter { path in
                if seen.contains(path) { return false }
                seen.insert(path)
                return true
            }
    }

    private func bundleWorkspaceCandidates() -> [String] {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            return [FileManager.default.currentDirectoryPath]
        }

        let distURL = bundleURL.deletingLastPathComponent()
        let workspaceURL = distURL.deletingLastPathComponent()
        if distURL.lastPathComponent == "dist" {
            return [workspaceURL.path]
        }
        return [FileManager.default.currentDirectoryPath]
    }

    private func commonProjectCandidates() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent("Projects"),
            home.appendingPathComponent("Developer"),
            home.appendingPathComponent("Code")
        ]

        var results: [String] = []
        for root in roots where isDirectory(root.path) {
            results.append(root.path)
            results.append(contentsOf: childDirectories(of: root, depth: 2, limit: 120))
        }
        return results
    }

    private func childDirectories(of root: URL, depth: Int, limit: Int) -> [String] {
        guard depth > 0, limit > 0 else { return [] }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var results: [String] = []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard results.count < limit else { break }
            guard isDirectory(child.path), !child.lastPathComponent.hasPrefix(".") else { continue }
            results.append(child.path)
            if depth > 1 {
                results.append(contentsOf: childDirectories(of: child, depth: depth - 1, limit: limit - results.count))
            }
        }
        return results
    }

    private func score(path: String, inputTokens: Set<String>) -> Int {
        let url = URL(fileURLWithPath: path)
        let nameTokens = tokens(from: url.lastPathComponent)
        let pathTokens = tokens(from: path)
        let nameMatches = inputTokens.intersection(nameTokens).count
        let pathMatches = inputTokens.intersection(pathTokens).count
        return nameMatches * 5 + pathMatches
    }

    private func tokens(from text: String) -> Set<String> {
        let pieces = text
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 2 }
        return Set(pieces)
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
