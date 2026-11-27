import AppKit
import Foundation

/// `window.orc.ai.generateImage`: makes or edits an image with the image tool of the Codex CLI, for apps that declare the
/// `imageGeneration` permission. Codex saves what it generates under ~/.codex/generated_images/<thread>; Orc reads it
/// back from there and hands the page a data URL.
@MainActor
enum ImageGenerationService {
    struct GenerationError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let timeout: TimeInterval = 240
    static let maxInputImages = 4
    private static var running = 0

    static let aspects: [String: String] = ["1:1": "square (1:1)", "4:5": "portrait (4:5)", "3:4": "portrait (3:4)", "9:16": "tall portrait (9:16)",
                                            "16:9": "wide landscape (16:9)", "3:2": "landscape (3:2)"]

    /// params: prompt (required), images (data URLs to use as references or to edit, up to 4), transparent (bool),
    /// aspect ("1:1", "4:5", "3:4", "9:16", "16:9" or "3:2"; a framing request, the tool may still pick its own size).
    static func generate(params: [String: Any], app: MiniAppDefinition, settings: AppSettings) async throws -> [String: Any] {
        let prompt = (params["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw GenerationError(message: "Describe the image to generate.") }
        guard prompt.count <= 4000 else { throw GenerationError(message: "The prompt is longer than 4000 characters.") }
        guard running < 2 else { throw GenerationError(message: "Two images are already being generated; wait for them to finish.") }
        guard let executable = WorkerKind.codex.chatExecutable else {
            throw GenerationError(message: "Image generation uses the Codex CLI, which is not installed.")
        }
        running += 1
        defer { running -= 1 }

        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orc-image-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var inputs: [String] = []
        for (index, source) in ((params["images"] as? [String]) ?? []).prefix(maxInputImages).enumerated() {
            guard let comma = source.firstIndex(of: ","), source.hasPrefix("data:image/"),
                  let data = Data(base64Encoded: String(source[source.index(after: comma)...])) else {
                throw GenerationError(message: "images must be data:image/... URLs.")
            }
            let file = folder.appendingPathComponent("input-\(index + 1).png")
            try data.write(to: file)
            inputs.append(file.path)
        }

        let transparent = params["transparent"] as? Bool == true
        let framing = (params["aspect"] as? String).flatMap { aspects[$0] }.map { "\nFraming: \($0) image." } ?? ""
        let instructions = """
        Use your image generation tool exactly once to make the image described below\(inputs.isEmpty ? "" : ", using the attached image\(inputs.count == 1 ? "" : "s") as described")\(transparent ? ", with a transparent background" : ""). Do not run commands, write files or ask questions. After the image is generated, reply with the single word DONE.

        Image request:
        \(prompt)\(framing)
        """

        var settings = settings
        settings.codexPath = executable
        let model = WorkerKind.resolvedChatModel(settings.chatWorker == .codex ? settings.chatModel : nil,
                                                 in: WorkerKind.codex.chatModels, default: WorkerKind.codex.defaultChatModel)
        let started = Date()
        AppLog.info("Generating an image (\(inputs.count) input image(s))", source: "tool", app: app.logKey)
        let thread: String = try await withCheckedThrowingContinuation { continuation in
            var thread: String?
            var done = false
            func finish(_ result: Result<String, Error>) {
                guard !done else { return }
                done = true
                continuation.resume(with: result)
            }
            let session = ChatReplySession { event in
                switch event {
                case .activity(let step): if step.id == "thread", let id = step.detail { thread = id }
                case .completed: thread.map { finish(.success($0)) } ?? finish(.failure(GenerationError(message: "Codex did not start a session.")))
                case .failed(let message): finish(.failure(GenerationError(message: message)))
                case .started, .updated: break
                }
            }
            session.start(input: instructions, projectPath: folder.path, worker: .codex, model: model, settings: settings, memory: [],
                          chatOnly: true, reasoningEffort: "low", sandbox: "read-only", imagePaths: inputs, plainPrompt: true)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !done else { return }
                session.terminate()
                finish(.failure(GenerationError(message: "No image after \(Int(timeout)) seconds.")))
            }
        }

        guard !thread.contains("/") else { throw GenerationError(message: "Unexpected Codex session id.") }
        let generated = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/generated_images/\(thread)", isDirectory: true)
        let files = ((try? FileManager.default.contentsOfDirectory(at: generated, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { ["png", "jpg", "jpeg", "webp"].contains($0.pathExtension.lowercased()) }
            .filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >= started.addingTimeInterval(-2) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let file = files.last, let data = try? Data(contentsOf: file) else {
            AppLog.error("Image generation returned no image", source: "tool", app: app.logKey)
            throw GenerationError(message: "Codex finished without an image. Is image generation available for your account?")
        }
        let size = NSImage(data: data)?.representations.first.map { ($0.pixelsWide, $0.pixelsHigh) } ?? (0, 0)
        AppLog.info("Generated a \(size.0)×\(size.1) image in \(Int(Date().timeIntervalSince(started))) s", source: "tool", app: app.logKey)
        let type = file.pathExtension.lowercased() == "png" ? "png" : file.pathExtension.lowercased() == "webp" ? "webp" : "jpeg"
        return ["dataURL": "data:image/\(type);base64,\(data.base64EncodedString())", "width": size.0, "height": size.1]
    }
}
