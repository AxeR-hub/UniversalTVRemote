import SwiftUI

struct QuickSettingsSheet: View {
    let deviceName: String
    let onSource: () -> Void
    let onImage: () -> Void
    let onSound: () -> Void
    let onNetwork: () -> Void
    let onAllSettings: () -> Void
    let onSleepTimer: (Int) -> Void
    let onCancelSleepTimer: () -> Void
    let onScreenOff: () -> Void
    let sleepTimerActive: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var sleepMinutes = 30
    @State private var showScreenOffInfo = false

    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ZStack {
            DarkBackdrop()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    sourceSection
                    imageSection
                    soundSection
                    powerSection
                    connectivitySection
                    allSettingsButton
                    Text("Доступные действия зависят от марки и модели телевизора. Там, где производитель не предоставляет прямую команду, UniRemote открывает соответствующий раздел меню ТВ.")
                        .font(.system(.caption2, design: .rounded))
                        .foregroundStyle(.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
                .padding(20)
                .padding(.bottom, 24)
            }
        }
        .preferredColorScheme(.dark)
        .alert("Выключение только экрана", isPresented: $showScreenOffInfo) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text("Эта функция доступна не на всех телевизорах. Для безопасной работы её нужно реализовать отдельно для конкретной модели. Сейчас таймер сна выключает телевизор целиком.")
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Быстрые настройки")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
                Text(deviceName)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(.white.opacity(0.09)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1))
            }
            .buttonStyle(PressStyle())
        }
    }

    private var sourceSection: some View {
        settingsCard(title: "Входы и источники", icon: "rectangle.connected.to.line.below") {
            LazyVGrid(columns: columns, spacing: 9) {
                sourceButton("HDMI", detail: "HDMI 1 / 2 / 3")
                sourceButton("ТВ", detail: "Антенна / кабель")
                sourceButton("AV", detail: "Композитный вход")
                sourceButton("USB", detail: "USB-устройства")
            }
            Text("Откроется список входов телевизора — выбери нужный источник на его экране.")
                .font(.system(.caption2, design: .rounded))
                .foregroundStyle(.white.opacity(0.48))
        }
    }

    private var imageSection: some View {
        settingsCard(title: "Изображение", icon: "sun.max") {
            Text("Режимы изображения")
                .font(.system(.caption, design: .rounded).weight(.medium))
                .foregroundStyle(.white.opacity(0.62))
            chipGrid(["Стандартный", "Кино", "Спорт", "Игра", "Яркий"])
            Button(action: onImage) {
                actionRow("Открыть настройки изображения", icon: "slider.horizontal.3")
            }
            .buttonStyle(PressStyle())
        }
    }

    private var soundSection: some View {
        settingsCard(title: "Звук", icon: "speaker.wave.2") {
            Text("Звуковые профили")
                .font(.system(.caption, design: .rounded).weight(.medium))
                .foregroundStyle(.white.opacity(0.62))
            chipGrid(["Стандарт", "Музыка", "Кино", "Новости"])
            Text("Устройство вывода")
                .font(.system(.caption, design: .rounded).weight(.medium))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.top, 3)
            chipGrid(["Динамики ТВ", "Bluetooth", "HDMI ARC"])
            Button(action: onSound) {
                actionRow("Открыть настройки звука", icon: "waveform")
            }
            .buttonStyle(PressStyle())
        }
    }

    private var powerSection: some View {
        settingsCard(title: "Питание и таймер сна", icon: "moon.zzz") {
            HStack {
                Text("Выключить через")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Picker("Таймер сна", selection: $sleepMinutes) {
                    Text("15 мин").tag(15)
                    Text("30 мин").tag(30)
                    Text("45 мин").tag(45)
                    Text("60 мин").tag(60)
                    Text("90 мин").tag(90)
                    Text("120 мин").tag(120)
                }
                .tint(.white)
                .labelsHidden()
            }
            HStack(spacing: 10) {
                Button {
                    onSleepTimer(sleepMinutes)
                } label: {
                    Label("Запустить таймер", systemImage: "timer")
                        .font(.system(.caption, design: .rounded).weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(Color.blue.opacity(0.72)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(PressStyle())
                if sleepTimerActive {
                    Button(action: onCancelSleepTimer) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(.white.opacity(0.10)))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            if sleepTimerActive {
                Label("Таймер сна активен", systemImage: "checkmark.circle.fill")
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.green)
            }
            Button {
                onScreenOff()
                showScreenOffInfo = true
            } label: {
                actionRow("Выключить только экран", icon: "display")
            }
            .buttonStyle(PressStyle())
        }
    }

    private var connectivitySection: some View {
        settingsCard(title: "Сеть и беспроводные устройства", icon: "wifi") {
            HStack(spacing: 10) {
                statusPill("Wi-Fi", icon: "wifi")
                statusPill("Bluetooth", icon: "wave.3.right")
            }
            Button(action: onNetwork) {
                actionRow("Открыть настройки сети и Bluetooth", icon: "antenna.radiowaves.left.and.right")
            }
            .buttonStyle(PressStyle())
        }
    }

    private var allSettingsButton: some View {
        Button(action: onAllSettings) {
            HStack(spacing: 12) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 17, weight: .semibold))
                Text("Все настройки телевизора")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.blue.opacity(0.24))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.blue.opacity(0.42), lineWidth: 1)
            )
        }
        .buttonStyle(PressStyle())
    }

    private func settingsCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(.white)
            content()
        }
        .padding(15)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
        )
    }

    private func sourceButton(_ title: String, detail: String) -> some View {
        Button(action: onSource) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.white.opacity(0.48))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
        }
        .buttonStyle(PressStyle())
    }

    private func chipGrid(_ values: [String]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 7) {
            ForEach(values, id: \.self) { value in
                Text(value)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.055)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
            }
        }
    }

    private func actionRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .frame(width: 20)
            Text(title)
                .font(.system(.caption, design: .rounded).weight(.medium))
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .opacity(0.55)
        }
        .foregroundStyle(.white.opacity(0.88))
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func statusPill(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.system(.caption2, design: .rounded).weight(.medium))
            .foregroundStyle(.white.opacity(0.7))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(0.07)))
    }
}
