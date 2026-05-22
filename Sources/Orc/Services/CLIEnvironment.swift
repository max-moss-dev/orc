import Foundation

enum CLIEnvironment {
    static func build(forExecutableAtPath executablePath: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment

        let executableDirectory = URL(fileURLWithPath: executablePath)
            .deletingLastPathComponent()
            .path

        let basePaths = [
            executableDirectory,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]

        let existingPath = environment["PATH"] ?? ""
        var orderedPaths: [String] = []
        for path in basePaths + existingPath.split(separator: ":").map(String.init) {
            guard !path.isEmpty, !orderedPaths.contains(path) else { continue }
            orderedPaths.append(path)
        }
        environment["PATH"] = orderedPaths.joined(separator: ":")

        if environment["NVM_BIN"]?.isEmpty != false {
            environment["NVM_BIN"] = executableDirectory
        }
        if environment["NVM_DIR"]?.isEmpty != false,
           let home = environment["HOME"], !home.isEmpty {
            environment["NVM_DIR"] = home + "/.nvm"
        }

        return environment
    }
}
