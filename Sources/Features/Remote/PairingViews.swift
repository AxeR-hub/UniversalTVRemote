import SwiftUI

struct PinInputView: View {
    let kind: DriverKind
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var pin = ""
    @FocusState private var isFocused: Bool

    private var expectedLength: Int { kind.pairingCodeLength }
    private var normalizedPin: String { kind.normalizedPairingCode(pin) }
    private var isValid: Bool { normalizedPin.count == expectedLength }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.cyan)

            Text("Сопряжение Android TV")
                .font(.headline)
                .foregroundStyle(.white)

            Text("Введите код, показанный на экране телевизора. Требуется ровно \(expectedLength) шестнадцатеричных символов (0–9, A–F).")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)

            TextField("Код сопряжения", text: $pin)
                .font(.system(.title2, design: .monospaced, weight: .semibold))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .multilineTextAlignment(.center)
                .focused($isFocused)
                .padding(12)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                }

            HStack(spacing: 10) {
                Button("Отмена", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .tint(.white.opacity(0.8))

                Button("Подтвердить") {
                    onSubmit(normalizedPin)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(!isValid)
            }
        }
        .onAppear { isFocused = true }
    }
}

struct PairingPromptView: View {
    let kind: DriverKind

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(.cyan)
                .scaleEffect(1.15)

            Text("Подтвердите подключение")
                .font(.headline)
                .foregroundStyle(.white)

            Text(kind.pairingHint)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)

            Text("После подтверждения на телевизоре приложение продолжит подключение автоматически.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
