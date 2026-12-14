import SwiftUI

struct PinInputView: View {
    var onSubmit: (String) -> Void
    var onCancel: () -> Void
    @State private var pin = ""

    var body: some View {
        VStack(spacing: 10) {
            Text("Введите код с экрана телевизора")
                .font(.subheadline)
            TextField("PIN", text: $pin)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
            HStack(spacing: 12) {
                Button("Отмена", role: .destructive, action: onCancel)
                    .buttonStyle(.bordered)
                Button("Подключить") {
                    onSubmit(pin)
                }
                .buttonStyle(.borderedProminent)
                .disabled(pin.count < 3)
            }
        }
        .padding(.horizontal)
    }
}

struct PairingPromptView: View {
    let kind: DriverKind
    var onRetry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(kind.pairingHint)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Подтвердил(а) на ТВ — продолжить") {
                onRetry()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal)
    }
}

struct KeyboardSheet: View {
    let hasLiveInput: Bool
    var onSubmit: (String, Bool) -> Void

    @State private var text = ""
    @State private var sentCount = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Ввод текста на ТВ")
                .font(.headline)
            TextField("Текст…", text: $text)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
                .onSubmit {
                    onSubmit(text, true)
                    text = ""
                }
            if hasLiveInput {
                Toggle(isOn: .constant(true)) {
                    Text("Отправляется по мере набора")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .disabled(true)
                .padding(.horizontal)
            }
            HStack(spacing: 12) {
                if !hasLiveInput {
                    Button("Отправить текст") {
                        onSubmit(text, false)
                        text = ""
                    }
                    .buttonStyle(.bordered)
                    .disabled(text.isEmpty)
                }
                Button(hasLiveInput ? "Enter" : "Отправить + Enter") {
                    onSubmit(hasLiveInput ? "" : text, true)
                    text = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.isEmpty && !hasLiveInput)
            }
            Button("Закрыть") { dismiss() }
                .buttonStyle(.borderless)
            Spacer()
        }
        .padding(.top, 24)
        .onChange(of: text) { newValue in
            guard hasLiveInput else { return }
            defer { sentCount = newValue.count }
            guard newValue.count > sentCount else { return }
            let addition = String(newValue.suffix(newValue.count - sentCount))
            if !addition.isEmpty {
                onSubmit(addition, false)
            }
        }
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
                try? recognizer.start()
            }
        }
        .onDisappear { recognizer.stop() }
    }

    private func toggleListening() {
        if recognizer.isListening {
            recognizer.stop()
        } else {
            try? recognizer.start()
        }
    }
}
