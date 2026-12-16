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
    private var recordingID: UUID?

    func prepare(localeIdentifier: String = "ru-RU") async -> Bool {
        stop()

        let micGranted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
        guard micGranted else {
            statusText = "Разрешите UniRemote доступ к микрофону iPhone в настройках iOS"
            return false
        }

        let speechStatus = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            statusText = "Разрешите распознавание речи для UniRemote в настройках iOS"
            return false
        }

        let locale = Locale(identifier: localeIdentifier)
        guard let candidate = SFSpeechRecognizer(locale: locale), candidate.isAvailable else {
            statusText = "Распознавание речи для выбранного языка сейчас недоступно"
            return false
        }

        recognizer = candidate
        statusText = "Готово. Используется микрофон iPhone."
        return true
    }

    func start() throws {
        stop()
        guard let recognizer, recognizer.isAvailable else {
            statusText = "Распознавание речи недоступно"
            throw DriverError.unsupported("распознавание речи недоступно")
        }

        transcript = ""
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.defaultToSpeaker, .duckOthers, .allowBluetoothHFP]
        )
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        // Prefer the iPhone's built-in microphone even if another audio route
        // (for example, a Bluetooth accessory) is available.
        if let builtInMic = audioSession.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? audioSession.setPreferredInput(builtInMic)
        }

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            statusText = "Не удалось получить аудиопоток с микрофона iPhone"
            throw DriverError.connectionFailed("Микрофон iPhone не предоставляет аудиоданные")
        }

        let recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.taskHint = .search
        request = recognitionRequest

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            recognitionRequest.append(buffer)
        }
        inputTapInstalled = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            tearDownAudio(deactivateSession: true)
            request = nil
            statusText = "Не удалось включить микрофон iPhone: \(error.localizedDescription)"
            throw error
        }

        isListening = true
        statusText = "Говорите…"
        let recordingID = UUID()
        self.recordingID = recordingID
        recognitionTask = recognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.recordingID == recordingID else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.recordingID = nil
                        self.statusText = "Речь распознана. Можно отправить текст на ТВ."
                        self.isListening = false
                        self.tearDownAudio(deactivateSession: true)
                        self.request = nil
                        self.recognitionTask = nil
                    }
                }
                if let error {
                    self.recordingID = nil
                    self.statusText = "Ошибка распознавания: \(error.localizedDescription)"
                    self.isListening = false
                    self.tearDownAudio(deactivateSession: true)
                    self.request = nil
                    self.recognitionTask = nil
                }
            }
        }
    }

    func stop() {
        recordingID = nil
        if isListening {
            statusText = transcript.isEmpty
                ? "Запись остановлена — речь не распознана"
                : "Запись остановлена. Можно отправить распознанный текст."
        }
        tearDownAudio(deactivateSession: true)
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
    }

    private func tearDownAudio(deactivateSession: Bool) {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if inputTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            inputTapInstalled = false
        }
        request?.endAudio()
        isListening = false
        if deactivateSession {
            try? AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        }
    }
}
