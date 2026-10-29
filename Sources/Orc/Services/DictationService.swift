import AVFoundation
import Foundation
import Speech

@MainActor
final class DictationService: ObservableObject {
    @Published var isRecording = false
    @Published var statusMessage: String?

    private let recognizer = SFSpeechRecognizer()
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var onTranscript: ((String) -> Void)?
    /// Bumped for every recording so late results of an earlier one cannot touch the current text.
    private var generation = 0

    func toggle(onTranscript: @escaping (String) -> Void) {
        if isRecording {
            stop()
        } else {
            start(onTranscript: onTranscript)
        }
    }

    /// Stops listening but keeps the recognizer running briefly so it can deliver the words it already heard;
    /// cancelling at once drops them (and can report an empty result that wipes the text box).
    func stop() {
        guard isRecording else { return }
        isRecording = false
        statusMessage = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        let task = recognitionTask
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.recognitionTask === task else { return }
            task?.cancel()
            self.recognitionTask = nil
        }
    }

    private func start(onTranscript: @escaping (String) -> Void) {
        self.onTranscript = onTranscript

        SFSpeechRecognizer.requestAuthorization { [weak self] speechStatus in
            AVCaptureDevice.requestAccess(for: .audio) { microphoneAllowed in
                Task { @MainActor in
                    guard let self else { return }
                    guard speechStatus == .authorized, microphoneAllowed else {
                        self.statusMessage = "Speech or microphone permission is not enabled."
                        return
                    }
                    self.beginRecognition()
                }
            }
        }
    }

    private func beginRecognition() {
        stop()
        recognitionTask?.cancel()
        recognitionTask = nil
        generation += 1
        let current = generation

        let inputNode = audioEngine.inputNode
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request

        recognitionTask = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if !text.isEmpty { self.onTranscript?(text) }
                    if result.isFinal { self.recognitionTask = nil }
                }
                if error != nil {
                    self.recognitionTask = nil
                    self.stop()
                }
            }
        }

        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true
            statusMessage = "Listening..."
        } catch {
            statusMessage = "Dictation failed: \(error.localizedDescription)"
            stop()
        }
    }
}
