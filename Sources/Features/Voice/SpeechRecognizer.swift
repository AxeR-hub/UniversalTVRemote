import AVFoundation
import Speech
import Foundation

@MainActor
final class SpeechRecognizer: ObservableObject {
    @Published var transcript = ""
    @Published var isListening = false
    @Published var statusText = ""

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()

    func prepare() async -> Bool {
        let micGranted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
        guard micGranted else {
            statusText = "Нет доступа к микрофону"
            return false
        }

        let speechStatus = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            statusText = "Нет доступа к распознаванию речи"
            return false
        }

        let locale = Locale.current
        if locale.identifier.lowercased().hasPrefix("ru") {
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
        }
        if recognizer == nil {
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        }
        if recognizer == nil {
            recognizer = SFSpeechRecognizer()
        }

        guard let recognizer, recognizer.isAvailable else {
            statusText = "Распознавание речи сейчас недоступно"
            return false
        }
        statusText = ""
        return true
    }

    func start() throws {
        stop()
        guard let recognizer, recognizer.isAvailable else {
            statusText = "Распознавание речи недоступно"
            throw DriverError.unsupported("распознавание речи недоступно")
        }

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            request.append(buffer)
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            self.request = nil
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            statusText = "Не удалось включить микрофон: \(error.localizedDescription)"
            throw error
        }

        isListening = true
        statusText = "Говорите…"
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                }
                if let error {
                    self.statusText = "Ошибка распознавания: \(error.localizedDescription)"
                    self.stop()
                } else if result?.isFinal == true {
                    self.statusText = "Распознавание завершено"
                    self.stop()
                }
            }
        }
    }

    func stop() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        recognitionTask?.cancel()
        request = nil
        recognitionTask = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
