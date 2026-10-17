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

    func toggle(onTranscript: @escaping (String) -> Void) {
        if isRecording {
            stop()
        } else {
            start(onTranscript: onTranscript)
        }
    }

    func stop() {
        guard isRecording else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        isRecording = false
        statusMessage = nil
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

        let inputNode = audioEngine.inputNode
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request

        recognitionTask = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.onTranscript?(result.bestTranscription.formattedString)
                }
                if error != nil || result?.isFinal == true {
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
