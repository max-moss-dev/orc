import Foundation

enum TerminalSessionEvent {
    case started(processID: Int32)
    case output(String)
    case completed(exitCode: Int32)
    case failed(String)
}

final class TerminalSessionRunner {
    let id: UUID

    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let inputPipe = Pipe()
    private let eventHandler: @MainActor (TerminalSessionEvent) -> Void

    init(id: UUID = UUID(), eventHandler: @escaping @MainActor (TerminalSessionEvent) -> Void) {
        self.id = id
        self.eventHandler = eventHandler
    }

    func start(command: String, workingDirectory: String?) {
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        if let workingDirectory,
           !workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData)
        }

        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.outputPipe.fileHandleForReading.readabilityHandler = nil
            self.errorPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                self.eventHandler(.completed(exitCode: process.terminationStatus))
            }
        }

        do {
            try process.run()
            Task { @MainActor in
                self.eventHandler(.started(processID: self.process.processIdentifier))
            }
        } catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                self.eventHandler(.failed("Could not start terminal session: \(error.localizedDescription)"))
            }
        }
    }

    func sendInput(_ text: String) {
        guard process.isRunning else { return }
        let normalized = text.hasSuffix("\n") ? text : text + "\n"
        inputPipe.fileHandleForWriting.write(Data(normalized.utf8))
    }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    private func consume(_ data: Data) {
        guard !data.isEmpty,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return
        }

        Task { @MainActor in
            self.eventHandler(.output(text))
        }
    }
}
