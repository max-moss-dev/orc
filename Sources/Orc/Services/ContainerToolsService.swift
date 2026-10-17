import AppKit
import Foundation

/// Fixed executable paths and argument arrays keep generated pages away from arbitrary shell execution.
actor ContainerToolsService {
    static let shared = ContainerToolsService()
    private var changing = false
    private var diskCache: [[String: Any]] = []
    private var diskReading = false
    private var largeItemsReading = false
    private var largeItemsCache: [[String: Any]] = []
    struct Plan: Sendable {
        let tool: String
        let arguments: [String]
        let title: String
        let impact: String
        var command: String { ([tool] + arguments).joined(separator: " ") }
    }
    struct Output: Sendable { let text: String; let status: Int32 }
    enum ToolError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
    }
    static func executable(_ tool: String) throws -> String {
        let paths = tool == "docker" ? ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"] : ["/opt/homebrew/bin/ddev", "/usr/local/bin/ddev"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw ToolError.message("\(tool) is not installed.") }
        return path
    }
    static func plan(action: String, target: String) throws -> Plan {
        func valid(_ pattern: String) throws {
            guard target.range(of: pattern, options: .regularExpression) != nil else { throw ToolError.message("Invalid resource identifier.") }
        }
        switch action {
        case "pruneBuildCache": return Plan(tool: "docker", arguments: ["builder", "prune", "--force"], title: "Prune build cache?", impact: "Remove dangling build cache from the current Docker engine. Future builds may take longer. Containers and volumes are retained.")
        case "pruneAllBuildCache": return Plan(tool: "docker", arguments: ["builder", "prune", "--all", "--force"], title: "Prune all unused build cache?", impact: "Delete all unused build cache from the current Docker engine. Future builds may need to rebuild or download layers. Containers and volumes are retained.")
        case "pruneImages": return Plan(tool: "docker", arguments: ["image", "prune", "--force"], title: "Prune dangling images?", impact: "Delete dangling, untagged Docker images. They may need to be rebuilt. Tagged images and volumes are retained.")
        case "pruneContainers": return Plan(tool: "docker", arguments: ["container", "prune", "--force"], title: "Remove all stopped containers?", impact: "Permanently remove all stopped containers in the current Docker engine, including DDEV containers. Files in their writable layers will be lost. Named volumes are retained.")
        case "removeContainer":
            try valid("^[a-f0-9]{12,64}$")
            return Plan(tool: "docker", arguments: ["rm", target], title: "Remove container \(target)?", impact: "Permanently delete this stopped container and its writable layer. Running containers will be refused. Volumes are retained.")
        case "stopContainer":
            try valid("^[a-f0-9]{12,64}$")
            return Plan(tool: "docker", arguments: ["stop", "--time", "20", target], title: "Stop container \(target)?", impact: "Stop this container. Any service it provides will be interrupted; its data is retained.")
        case "removeVolume":
            try valid("^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,254}$")
            return Plan(tool: "docker", arguments: ["volume", "rm", target], title: "Permanently delete volume \(target)?", impact: "All data in this volume will be permanently lost, potentially including a DDEV database. There is no automatic backup. Docker refuses volumes referenced by containers.")
        case "stopDDEV":
            return Plan(tool: "ddev", arguments: ["poweroff", "--skip-hooks"], title: "Stop all DDEV projects?", impact: "Stop DDEV and remove its containers so shared cache volumes can be removed. All project services will be interrupted. Project code and database volumes are retained.")
        case "removeImage":
            try valid("^(sha256:)?[a-f0-9]{12,64}$")
            return Plan(tool: "docker", arguments: ["image", "rm", target], title: "Remove Docker image?", impact: "Remove this image from the current Docker engine. Docker refuses images used by containers. It may need to be downloaded or rebuilt later.")
        case "stopProject", "deleteProject":
            try valid("^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,100}$")
            return action == "stopProject"
                ? Plan(tool: "ddev", arguments: ["stop", target], title: "Stop DDEV project \(target)?", impact: "Stop this project's services. Its database and code are retained.")
                : Plan(tool: "ddev", arguments: ["delete", "--yes", "--omit-snapshot=false", "--clean-containers=false", "--skip-hooks", target], title: "Delete DDEV project \(target)?", impact: "DDEV will snapshot the database, then remove the project containers, database volumes, and registration. Code is retained. Verify you have a separate backup before continuing.")
        default: throw ToolError.message("Unsupported container action.")
        }
    }
    static func run(_ tool: String, _ arguments: [String], timeout: Double = 25) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try executable(tool))
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["DDEV_NONINTERACTIVE"] = "true"
        process.environment = environment
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orc-container-" + UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        process.waitUntilExit()
        timer.cancel()
        let data = try Data(contentsOf: url)
        return Output(text: String(decoding: data.suffix(2_000_000), as: UTF8.self), status: process.terminationStatus)
    }
    static func jsonLines(_ text: String) -> [[String: Any]] {
        text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }
    func snapshot() async -> [String: Any] {
        await Task.detached(priority: .utility) {
            var result: [String: Any] = ["ok": true]
            do {
                let containers = try Self.run("docker", ["ps", "-a", "--format", "{{json .}}"], timeout: 8)
                guard containers.status == 0 else { throw ToolError.message(containers.text) }
                result["containers"] = Self.jsonLines(containers.text)
                result["context"] = try Self.run("docker", ["context", "show"], timeout: 3).text.trimmingCharacters(in: .whitespacesAndNewlines)
                let volumes = try Self.run("docker", ["volume", "ls", "--format", "{{json .}}"], timeout: 8)
                result["volumes"] = Self.jsonLines(volumes.text)

            } catch { result["dockerError"] = error.localizedDescription }
            do {
                let list = try Self.run("ddev", ["list", "--json-output"], timeout: 12)
                let events = Self.jsonLines(list.text)
                let projectLists = events.compactMap { event -> [[String: Any]]? in
                    if let projects = event["raw"] as? [[String: Any]] { return projects }
                    return (event["raw"] as? [String: Any])?["projects"] as? [[String: Any]]
                }
                if let projects = projectLists.max(by: { $0.count < $1.count }) {
                    result["projects"] = projects
                } else {
                    result["projects"] = []
                    result["ddevError"] = "DDEV returned no project inventory. " + String(list.text.prefix(300))
                }
                if list.status != 0 { result["ddevError"] = String(list.text.prefix(700)) }
            } catch { result["ddevError"] = error.localizedDescription }
            return result
        }.value
    }
    func diskUsage() async throws -> [String: Any] {
        guard !diskReading else { return ["disk": diskCache, "loading": true] }
        diskReading = true
        defer { diskReading = false }
        let output = try await Task.detached(priority: .utility) {
            try Self.run("docker", ["system", "df", "--format", "{{json .}}"], timeout: 120)
        }.value
        guard output.status == 0 else { throw ToolError.message("Docker disk accounting failed or timed out. Try Refresh inventory again.") }
        let rows = Self.jsonLines(output.text)
        guard !rows.isEmpty else { throw ToolError.message("Docker returned no disk usage data.") }
        diskCache = rows
        return ["disk": rows, "loading": false]
    }
    static let largeItemThreshold: Double = 3_000_000_000

    static func bytes(_ value: String) -> Double {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = token.range(of: "^[0-9]+(?:\\.[0-9]+)?", options: .regularExpression),
              let number = Double(token[range]) else { return 0 }
        let unit = token[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scale: [String: Double] = ["b": 1, "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12,
                                      "kib": 1024, "mib": 1_048_576, "gib": 1_073_741_824, "tib": 1_099_511_627_776]
        return number * (scale[unit] ?? 0)
    }

    /// Group project volumes before applying the threshold; never label databases as disposable cache.
    static func largeItems(details: [String: Any], stats: [[String: Any]]) -> [[String: Any]] {
        let volumes = details["Volumes"] as? [[String: Any]] ?? []
        let containers = details["Containers"] as? [[String: Any]] ?? []
        var items: [[String: Any]] = []
        var projects: [String: Double] = [:]
        for volume in volumes {
            let name = volume["Name"] as? String ?? ""
            let size = bytes(volume["Size"] as? String ?? "")
            let labels = (volume["Labels"] as? String ?? "").split(separator: ",")
            let prefix = "com.docker.compose.project=ddev-"
            if let project = labels.first(where: { $0.hasPrefix(prefix) }).map({ String($0.dropFirst(prefix.count)) }), !project.isEmpty {
                projects[project, default: 0] += size
            } else if size > largeItemThreshold {
                let unused = (volume["Links"] as? String ?? "0") == "0"
                items.append(["id": "volume-" + name, "name": name == "ddev-global-cache" ? "DDEV shared cache" : name,
                              "bytes": size, "kind": "disk", "detail": unused ? "Unused Docker volume" : "Docker volume · in use",
                              "action": unused ? "removeVolume" : (name == "ddev-global-cache" ? "stopDDEV" : ""),
                              "target": name, "actionLabel": unused ? "Remove" : "Stop DDEV"])
            }
        }
        for (name, size) in projects where size > largeItemThreshold {
            let running = containers.contains { ($0["Names"] as? String ?? "").hasPrefix("ddev-" + name + "-") && ($0["State"] as? String) == "running" }
            items.append(["id": "project-" + name, "name": name, "bytes": size, "kind": "disk", "detail": "DDEV project · database & files",
                          "action": "deleteProject", "target": name, "actionLabel": "Remove project", "canStop": running])
        }
        for container in containers {
            let size = bytes(container["Size"] as? String ?? "")
            if size > largeItemThreshold {
                let running = (container["State"] as? String) == "running"
                items.append(["id": "container-" + (container["ID"] as? String ?? ""), "name": container["Names"] as? String ?? "Container",
                              "bytes": size, "kind": "disk", "detail": "Container writable files",
                              "action": running ? "stopContainer" : "removeContainer", "target": container["ID"] as? String ?? "",
                              "actionLabel": running ? "Stop" : "Remove"])
            }
        }
        let cache = details["BuildCache"] as? [[String: Any]] ?? []
        let cacheTotal = cache.reduce(0.0) { $0 + bytes($1["Size"] as? String ?? "") }
        let reclaimable = cache.filter { String(describing: $0["InUse"] ?? "false") == "false" && String(describing: $0["Shared"] ?? "false") == "false" }
            .reduce(0.0) { $0 + bytes($1["Size"] as? String ?? "") }
        if cacheTotal > largeItemThreshold {
            items.append(["id": "build-cache", "name": "Docker build cache", "bytes": cacheTotal, "kind": "disk",
                          "detail": "Build layers", "reclaimableBytes": reclaimable,
                          "action": reclaimable > 0 ? "pruneAllBuildCache" : "", "target": "", "actionLabel": "Prune"])
        }
        for image in details["Images"] as? [[String: Any]] ?? [] {
            let size = bytes(image["UniqueSize"] as? String ?? "")
            if size > largeItemThreshold && (image["Containers"] as? String ?? "0") == "0" {
                items.append(["id": "image-" + (image["ID"] as? String ?? ""), "name": image["Repository"] as? String ?? "Docker image",
                              "bytes": size, "kind": "disk", "detail": "Unused Docker image · unique size",
                              "action": "removeImage", "target": image["ID"] as? String ?? "", "actionLabel": "Remove"])
            }
        }
        for stat in stats {
            let memory = bytes(String((stat["MemUsage"] as? String ?? "").split(separator: "/").first ?? ""))
            if memory > largeItemThreshold {
                items.append(["id": "ram-container-" + (stat["ID"] as? String ?? ""), "name": stat["Name"] as? String ?? "Container",
                              "bytes": memory, "kind": "ram", "detail": "Container memory", "action": "stopContainer",
                              "target": stat["ID"] as? String ?? "", "actionLabel": "Stop"])
            }
        }
        return items.sorted { ($0["bytes"] as? Double ?? 0) > ($1["bytes"] as? Double ?? 0) }
    }

    func largeUsage() async throws -> [String: Any] {
        guard !largeItemsReading else { return ["items": largeItemsCache, "loading": true] }
        largeItemsReading = true
        defer { largeItemsReading = false }
        let result = try await Task.detached(priority: .utility) { () -> [[String: Any]] in
            let output = try Self.run("docker", ["system", "df", "--verbose", "--format", "{{json .}}"], timeout: 120)
            guard output.status == 0, let data = output.text.data(using: .utf8),
                  let details = try? JSONSerialization.jsonObject(with: data) as? [String: Any], details["Volumes"] != nil else {
                throw ToolError.message("Docker storage could not be checked. Try Refresh.")
            }
            let stats = try Self.run("docker", ["stats", "--no-stream", "--format", "{{json .}}"], timeout: 12)
            return Self.largeItems(details: details, stats: stats.status == 0 ? Self.jsonLines(stats.text) : [])
        }.value
        largeItemsCache = result
        return ["items": result, "loading": false]
    }

    func execute(_ plan: Plan) async throws -> [String: Any] {
        guard !changing else { throw ToolError.message("Another container operation is still running.") }
        changing = true
        defer { changing = false }
        let output = try await Task.detached(priority: .utility) { try Self.run(plan.tool, plan.arguments, timeout: 180) }.value
        guard output.status == 0 else { throw ToolError.message(output.text.isEmpty ? "The command failed or timed out." : output.text) }
        return ["ok": true, "output": String(output.text.suffix(12_000))]
    }
}
