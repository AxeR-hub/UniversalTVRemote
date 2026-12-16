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
                .onSubmit { send(pressEnter: false) }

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

struct AndroidLiveKeyboard: View {
    let driver: AndroidTVRemote2Driver
    let onSubmit: (String, Bool) -> Void

    @State private var live = false
    @State private var text = ""
    @State private var message: String?

    var body: some View {
        VStack(spacing: 12) {
            Toggle("Синхронизировать с ТВ", isOn: $live)
            if live {
                TextField("Текст на телевизоре", text: $text)
                    .textFieldStyle(.roundedBorder)
                Button("Очистить поле на ТВ") { text = "" }
                    .disabled(text.isEmpty)
            } else {
                KeyboardSheet(onSubmit: onSubmit)
            }
            if let message {
                Text(message).font(.footnote)
            }
        }
        .padding()
        .task(id: live) {
            if live { await synchronize() }
        }
    }

    @MainActor
    private func synchronize() async {
        message = nil
        guard let initial = driver.activeTextField else {
            message = "Сначала откройте поле ввода на ТВ. Если приложение использует собственную клавиатуру, вводите с неё кнопками пульта."
            live = false
            return
        }
        var observed = initial
        text = initial.text
        do {
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 250_000_000)
                guard let current = driver.activeTextField, current.field == observed.field else {
                    message = "Поле на ТВ закрылось или изменилось."
                    break
                }
                if current != observed {
                    if text == observed.text { text = current.text }
                    observed = current
                }
                let target = text
                guard target != observed.text else { continue }
                try await driver.updateTextField(observed.field, from: observed.text, to: target)
                for _ in 0..<8 {
                    try await Task.sleep(nanoseconds: 150_000_000)
                    if driver.activeTextField?.text == target { break }
                }
                guard let confirmed = driver.activeTextField,
                      confirmed.field == observed.field, confirmed.text == target else {
                    message = "ТВ не подтвердил текст. Для этого поля используйте обычную отправку или клавиатуру на ТВ."
                    break
                }
                observed = confirmed
            }
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
        }
        live = false
    }
}

struct VoiceSheet: View {
    var onFinal: (String) -> Void
    @StateObject private var recognizer = SpeechRecognizer()
    @State private var prepared = false
    @State private var languageCode = "ru-RU"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Text("Голосовой ввод на ТВ")
                .font(.headline)
            HStack(spacing: 10) {
                languageButton("Русский", code: "ru-RU")
                languageButton("English", code: "en-US")
            }
            Text(recognizer.transcript.isEmpty ? "Говорите в микрофон iPhone" : recognizer.transcript)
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
            if !recognizer.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !recognizer.isListening {
                Button("Отправить текст на ТВ") {
                    onFinal(recognizer.transcript)
                    recognizer.stop()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            Button("Закрыть") { dismiss() }
                .buttonStyle(.borderless)
            Spacer()
        }
        .padding(.top, 24)
        .task(id: languageCode) {
            recognizer.stop()
            prepared = await recognizer.prepare(localeIdentifier: languageCode)
            if prepared {
                startListening()
            }
        }
        .onDisappear { recognizer.stop() }
    }

    private func languageButton(_ title: String, code: String) -> some View {
        Button {
            guard languageCode != code else { return }
            languageCode = code
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(languageCode == code ? Color.blue.opacity(0.8) : Color.white.opacity(0.1))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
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
