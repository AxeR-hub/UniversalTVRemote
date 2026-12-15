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
    private var inputTapInstalled = false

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

        let preferredLocales = Locale.current.identifier.lowercased().hasPrefix("ru")
            ? [Locale(identifier: "ru-RU"), Locale(identifier: "en-US"), Locale.current]
            : [Locale(identifier: "en-US"), Locale.current]
        recognizer = nil
        for locale in preferredLocales {
            if let candidate = SFSpeechRecognizer(locale: locale), candidate.isAvailable {
                recognizer = candidate
                break
            }
        }

        guard recognizer != nil else {
            statusText = "Распознавание речи сейчас недоступно для выбранных языков"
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
        inputTapInstalled = true
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            if inputTapInstalled {
                inputNode.removeTap(onBus: 0)
                inputTapInstalled = false
            }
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
        if isListening && statusText == "Говорите…" {
            statusText = "Распознавание остановлено"
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if inputTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            inputTapInstalled = false
        }
        request?.endAudio()
        recognitionTask?.cancel()
        request = nil
        recognitionTask = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
