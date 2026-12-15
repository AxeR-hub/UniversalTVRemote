import SwiftUI

struct PinInputView: View {
    let kind: DriverKind
    var onSubmit: (String) -> Void
    var onCancel: () -> Void
    @State private var pin = ""

    private var normalizedPin: String { kind.normalizedPairingCode(pin) }
    private var isValid: Bool { normalizedPin.count == kind.pairingCodeLength }

    var body: some View {
        VStack(spacing: 10) {
            Text("Введите код с экрана телевизора")
                .font(.subheadline)
            Text("Ровно \(kind.pairingCodeLength) символа: 0–9, A–F")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("PIN", text: $pin)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)
            HStack(spacing: 12) {
                Button("Отмена", role: .destructive, action: onCancel)
                    .buttonStyle(.bordered)
                Button("Подключить") {
                    onSubmit(normalizedPin)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isValid)
            }
        }
        .padding(.horizontal)
    }
}

struct PairingPromptView: View {
    let kind: DriverKind

    var body: some View {
        VStack(spacing: 8) {
            Text(kind.pairingHint)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("Оставьте приложение открытым и убедитесь, что iPhone и телевизор подключены к одной локальной сети. Запрос разрешения может появиться не сразу; ожидание ограничено 30 секундами.")
                .font(.caption2)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("Если запрос не появился за 30 секунд, откройте меню устройства и запустите сопряжение повторно.")
                .font(.caption2)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }
}

struct KeyboardSheet: View {
    var onSubmit: (String, Bool) -> Void

    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Ввод текста на ТВ")
                .font(.headline)
            TextField("Текст…", text: $text)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
                .onSubmit { send(pressEnter: true) }

            Text("Введите текст и отправьте его на телевизор. Можно исправить текст до отправки.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            HStack(spacing: 12) {
                Button("Отправить текст") {
                    send(pressEnter: false)
                }
                .buttonStyle(.bordered)
                .disabled(text.isEmpty)

                Button("Отправить + Enter") {
                    send(pressEnter: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.isEmpty)
            }
            Button("Закрыть") { dismiss() }
                .buttonStyle(.borderless)
            Spacer()
        }
        .padding(.top, 24)
    }

    private func send(pressEnter: Bool) {
        guard !text.isEmpty else { return }
        onSubmit(text, pressEnter)
        text = ""
    }
}

struct VoiceSheet: View {
    var onFinal: (String) -> Void
    @StateObject private var recognizer = SpeechRecognizer()
    @State private var prepared = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Text("Голосовой поиск")
                .font(.headline)
            Text(recognizer.transcript.isEmpty ? "…" : recognizer.transcript)
                .font(.title3)
                .multilineTextAlignment(.center)
                .frame(minHeight: 60)
                .padding(.horizontal)
            if !recognizer.statusText.isEmpty {
                Text(recognizer.statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button {
                toggleListening()
            } label: {
                Image(systemName: recognizer.isListening ? "stop.circle.fill" : "mic.circle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(recognizer.isListening ? Color.red : Color.blue)
            }
            if !recognizer.transcript.isEmpty, !recognizer.isListening {
                Button("Искать на ТВ") {
                    onFinal(recognizer.transcript)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            Button("Закрыть") { dismiss() }
                .buttonStyle(.borderless)
            Spacer()
        }
        .padding(.top, 24)
        .task {
            prepared = await recognizer.prepare()
            if prepared {
                startListening()
            }
        }
        .onDisappear { recognizer.stop() }
    }

    private func toggleListening() {
        if recognizer.isListening {
            recognizer.stop()
        } else {
            startListening()
        }
    }

    private func startListening() {
        do {
            try recognizer.start()
        } catch {
            recognizer.statusText = error.localizedDescription
        }
    }
}
