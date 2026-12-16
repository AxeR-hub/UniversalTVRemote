import SwiftUI

struct RemoteView: View {
    @StateObject private var model: RemoteViewModel
    @State private var showKeyboard = false
    @State private var showVoice = false
    @State private var showDiagnostics = false
    @State private var showTLSResetConfirmation = false
    @State private var searchText = ""
    @State private var liveTextStatus: String?
    @State private var searchSyncActive = false
    @FocusState private var searchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(device: TVDevice) {
        _model = StateObject(wrappedValue: RemoteViewModel(device: device))
    }

    var body: some View {
        ZStack {
            DarkBackdrop()

            VStack(spacing: 14) {
                if model.device.kind == .dlna {
                    dlnaView
                } else {
                    searchBar
                    cornerRow
                    Spacer(minLength: 8)
                    padArea
                    Spacer(minLength: 8)
                    utilityRow
                    if model.hasPlayback || model.hasChannels {
                        secondaryRow
                    }
                    dock
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showKeyboard) {
            KeyboardSheet { text, enter in
                model.submitText(text, pressEnter: enter)
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showVoice) {
            VoiceSheet { query in
                model.submitText(query, pressEnter: false)
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsView(device: model.device)
        }
        .task {
            // Persist every device that is actually opened, including devices
            // discovered on the network. Do not rely on a row tap gesture:
            // NavigationLink may consume that gesture before it reaches the row.
            DeviceStore.shared.save(model.device)
            DeviceStore.shared.setLastDeviceID(model.device.id)
            await model.start()
        }
        .onDisappear { model.stop() }
    }

    private var dlnaView: some View {
        VStack(spacing: 24) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.left")
                        Circle().fill(phaseColor).frame(width: 7, height: 7)
                        Text(model.device.displayName)
                            .font(.system(.footnote, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                Spacer()
                deviceMenu
            }

            Spacer(minLength: 20)

            if model.hasPlayback {
                Text("Управление мультимедиа")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))

                HStack(spacing: 18) {
                    GlassCircleButton(systemImage: RemoteKey.rewind.symbolName,
                                      pointSize: 17, diameter: 54,
                                      action: { model.press(.rewind) })
                    GlassCircleButton(systemImage: RemoteKey.playPause.symbolName,
                                      pointSize: 20, diameter: 68, glowing: true,
                                      action: { model.press(.playPause) })
                    GlassCircleButton(systemImage: RemoteKey.stop.symbolName,
                                      pointSize: 17, diameter: 54,
                                      action: { model.press(.stop) })
                    GlassCircleButton(systemImage: RemoteKey.fastForward.symbolName,
                                      pointSize: 17, diameter: 54,
                                      action: { model.press(.fastForward) })
                }
            } else if model.hasAbsoluteVolume {
                Text("Доступна только регулировка громкости")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(.white.opacity(0.65))
            }

            if model.hasAbsoluteVolume {
                HStack(spacing: 12) {
                    Image(systemName: "speaker.fill")
                        .foregroundStyle(.white.opacity(0.7))
                    Slider(value: Binding(
                        get: { Double(model.volumePercent ?? 30) },
                        set: { model.setVolume(percent: Int($0)) }
                    ), in: 0...100)
                    .tint(.blue)
                }
                .padding(.horizontal, 24)
            }

            if case .failed(let message) = model.phase {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            } else if case .connecting = model.phase {
                ProgressView("Подключение…")
                    .tint(.white)
            }

            Spacer(minLength: 20)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            Button {
                searchFocused = false
                showVoice = true
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(
                        Circle().fill(
                            LinearGradient(colors: [Color.blue.opacity(0.9), Color.cyan.opacity(0.7)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                    )
                    .shadow(color: .blue.opacity(0.45), radius: 8)
            }
            .buttonStyle(PressStyle())

            TextField("Текст в активное поле ТВ…", text: $searchText)
                .focused($searchFocused)
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.white)
                .submitLabel(model.device.kind == .androidTV2 ? .done : .search)
                .onSubmit {
                    if model.device.kind != .androidTV2 {
                        model.voiceSearch(searchText)
                        searchText = ""
                    }
                    searchFocused = false
                }
                .overlay {
                    Button {
                        searchFocused.toggle()
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(searchFocused ? "Скрыть клавиатуру" : "Открыть клавиатуру")
                }

            Button {
                searchText = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white.opacity(0.4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Очистить поле")
            .opacity(searchText.isEmpty ? 0 : 1)
            .disabled(searchText.isEmpty || (model.device.kind == .androidTV2 && !searchFocused))
            .accessibilityHidden(searchText.isEmpty)
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .background(
            Capsule().fill(Color.white.opacity(0.08))
        )
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .task(id: searchFocused) {
            if searchFocused {
                searchSyncActive = true
            } else if searchSyncActive {
                // Let the current debounced edit finish as the keyboard closes.
                do {
                    try await Task.sleep(nanoseconds: 1_200_000_000)
                    searchSyncActive = false
                } catch {
                    return
                }
            }
        }
        .task(id: searchSyncActive) {
            if searchSyncActive, let driver = model.driver as? AndroidTVRemote2Driver {
                await synchronizeSearchText(with: driver)
            } else {
                liveTextStatus = nil
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let liveTextStatus {
                Text(liveTextStatus)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.85))
                    .offset(x: 12, y: 14)
                    .allowsHitTesting(false)
            }
        }

    }

    @MainActor
    private func synchronizeSearchText(with driver: AndroidTVRemote2Driver) async {
        var field = driver.activeTextField?.field
        var sync = AndroidTVTextSync(text: driver.activeTextField?.text ?? "")
        if field != nil { searchText = sync.draft }

        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: 60_000_000)
                guard let current = driver.activeTextField else {
                    liveTextStatus = "Откройте поле ввода на ТВ"
                    continue
                }
                liveTextStatus = nil
                if field != current.field {
                    field = current.field
                    sync = AndroidTVTextSync(text: current.text)
                    searchText = sync.draft
                    continue
                }
                let clock = ProcessInfo.processInfo.systemUptime
                sync.edit(searchText, at: clock)
                sync.receive(current.text, at: clock)
                if searchText != sync.draft { searchText = sync.draft }
                guard let update = sync.nextUpdate(at: clock) else { continue }
                try await driver.updateTextField(current.field, from: update.previous, to: update.target)
                sync.didSend(update.target, at: ProcessInfo.processInfo.systemUptime)
            } catch is CancellationError {
                return
            } catch {
                liveTextStatus = error.localizedDescription
                return
            }
        }
    }

    private var cornerRow: some View {
        HStack(spacing: 12) {
            GlassCircleButton(systemImage: "house", pointSize: 17, action: { model.press(.home) })

            Spacer()

            Button {
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                    Circle()
                        .fill(phaseColor)
                        .frame(width: 7, height: 7)
                    Text(model.device.displayName)
                        .font(.system(.footnote, design: .rounded))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.75))
            }
            .buttonStyle(.plain)

            Spacer()

            deviceMenu
        }
    }

    private var deviceMenu: some View {
        Menu {
            if model.hasApps {
                Section("Приложения") {
                    ForEach(AppShortcut.standard) { shortcut in
                        Button(shortcut.name) {
                            model.launchApp(shortcut)
                        }
                    }
                }
            }
            Section {
                if model.hasTextInput {
                    Button("Ввести текст") {
                        if model.device.kind == .androidTV2 {
                            searchFocused = true
                        } else {
                            showKeyboard = true
                        }
                    }
                }
                if model.device.kind == .androidTV2 {
                    Button("Настройки Thomson / TCL") { model.openTCLSettings() }
                }
                Button("Диагностика сети") { showDiagnostics = true }
                Button("Переподключить") {
                    Task { await model.connect() }
                }
                if model.device.kind != .dlna {
                    Button("Сопряжение заново", role: .destructive) {
                        Task { await model.pair() }
                    }
                    Button("Сбросить доверие к сертификату", role: .destructive) {
                        showTLSResetConfirmation = true
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .glassCircle()
        }
        .confirmationDialog(
            "Сбросить доверие к сертификату?",
            isPresented: $showTLSResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Сбросить доверие", role: .destructive) {
                Task { await model.resetTLSTrust() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Удаляется только сохранённый TLS-сертификат этого телевизора. Токен Samsung, ключ webOS и сертификат клиента Android TV останутся на месте. После сброса потребуется заново подтвердить сопряжение на телевизоре.")
        }
    }

    private var padArea: some View {
        TouchpadView(
            mode: .touchpad,
            showsPointer: model.showsPointer,
            onMove: { dx, dy in model.movePointer(dx: dx, dy: dy) },
            onClick: { model.showsPointer ? model.clickPointer() : model.press(.ok) },
            onCenter: { model.press(.ok) },
            onSwipe: { key in model.press(key) },
            onScroll: { dx, dy in model.scrollPointer(dx: dx, dy: dy) },
            onBack: { model.press(.back) },
            onLongPress: { model.press(.menu) }
        )
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 340)
        .overlay {
            if showsPairingCard {
                pairingCard
            }
        }
        .overlay(alignment: .bottom) {
            Text(actionHint)
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(.white.opacity(0.35))
                .lineLimit(1)
                .padding(.top, 10)
                .offset(y: 34)
        }
    }

    private var pairingCard: some View {
        Group {
            switch model.phase {
            case .awaitingPin:
                PinInputView(kind: model.device.kind) { pin in
                    model.submitPin(pin)
                } onCancel: {
                    model.cancelPin()
                }
            case .pairingPrompt:
                PairingPromptView(kind: model.device.kind)
            case .connecting:
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("Подключение…")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.white.opacity(0.8))
                }
            case .failed(let message):
                VStack(spacing: 10) {
                    Text(message)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(.red.opacity(0.9))
                        .multilineTextAlignment(.center)
                    Button("Повторить") {
                        Task { await model.connect() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }
            default:
                EmptyView()
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .padding(.horizontal, 12)
    }

    private var utilityRow: some View {
        HStack(spacing: 12) {
            GlassCircleButton(systemImage: RemoteKey.mute.symbolName,
                              pointSize: 15, diameter: 44,
                              action: { model.press(.mute) })

            GlassCircleButton(systemImage: "gearshape", pointSize: 15, diameter: 44,
                              action: { model.openSettings() })

            Spacer()

            if model.hasAbsoluteVolume {
                Slider(value: Binding(
                    get: { Double(model.volumePercent ?? 30) },
                    set: { model.setVolume(percent: Int($0)) }
                ), in: 0...100)
                .tint(.blue)
                .frame(maxWidth: 150)
            } else {
                Text(model.device.kind.displayName)
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.white.opacity(0.3))
            }

            Spacer()

            GlassCircleButton(systemImage: "rectangle.portrait.and.arrow.forward",
                              pointSize: 15, diameter: 44,
                              action: { model.press(.source) })
        }
    }

    private var secondaryRow: some View {
        HStack(spacing: 14) {
            if model.hasPlayback {
                GlassCircleButton(systemImage: RemoteKey.rewind.symbolName,
                                  pointSize: 13, diameter: 42,
                                  action: { model.press(.rewind) })
                GlassCircleButton(systemImage: RemoteKey.playPause.symbolName,
                                  pointSize: 13, diameter: 42,
                                  action: { model.press(.playPause) })
                GlassCircleButton(systemImage: RemoteKey.fastForward.symbolName,
                                  pointSize: 13, diameter: 42,
                                  action: { model.press(.fastForward) })
            }
            if model.hasChannels {
                GlassCircleButton(systemImage: RemoteKey.channelDown.symbolName,
                                  pointSize: 13, diameter: 42,
                                  action: { model.press(.channelDown) })
                GlassCircleButton(systemImage: RemoteKey.channelUp.symbolName,
                                  pointSize: 13, diameter: 42,
                                  action: { model.press(.channelUp) })
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var dock: some View {
        HStack(spacing: 0) {
            GlassCircleButton(systemImage: RemoteKey.power.symbolName,
                              pointSize: 19, diameter: 56,
                              glowing: true,
                              action: { model.press(.power) })
                .padding(.trailing, 16)

            GlassCircleButton(systemImage: RemoteKey.home.symbolName,
                              pointSize: 17, diameter: 48,
                              action: { model.press(.home) })
                .padding(.trailing, 10)

            GlassCircleButton(systemImage: RemoteKey.back.symbolName,
                              pointSize: 17, diameter: 48,
                              action: { model.press(.back) })
                .padding(.trailing, 10)

            VStack(spacing: 8) {
                Button { model.press(.volumeUp) } label: {
                    Image(systemName: RemoteKey.volumeUp.symbolName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())

                Button { model.press(.volumeDown) } label: {
                    Image(systemName: RemoteKey.volumeDown.symbolName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }

            DpadCluster { key in
                model.press(key)
            }
            .padding(.leading, 10)
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .background(
            Capsule().fill(Color.white.opacity(0.07))
        )
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.13), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }

    private var actionHint: String {
        if !model.lastAction.isEmpty {
            return model.lastAction
        }
        return model.showsPointer
            ? "Проведите пальцем — курсор, тап — клик"
            : "Свайп — навигация, тап — OK"
    }

    private var showsPairingCard: Bool {
        switch model.phase {
        case .awaitingPin, .pairingPrompt, .connecting, .failed:
            return true
        default:
            return false
        }
    }

    private var phaseColor: Color {
        switch model.phase {
        case .connected: return .green
        case .connecting, .awaitingPin, .pairingPrompt: return .orange
        case .failed: return .red
        default: return .gray
        }
    }
}

private struct DpadCluster: View {
    let onPress: (RemoteKey) -> Void

    var body: some View {
        VStack(spacing: 1) {
            dpadButton(.up, symbol: "chevron.up")

            HStack(spacing: 1) {
                dpadButton(.left, symbol: "chevron.left")
                dpadButton(.ok, symbol: "circle.fill", filled: true)
                dpadButton(.right, symbol: "chevron.right")
            }

            dpadButton(.down, symbol: "chevron.down")
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func dpadButton(_ key: RemoteKey, symbol: String, filled: Bool = false) -> some View {
        Button {
            onPress(key)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: filled ? 7 : 10, weight: .bold))
                .foregroundStyle(filled ? Color.white.opacity(0.9) : Color.white.opacity(0.75))
                // Keep the visible center glyph small, but give OK a generous,
                // circular hit target so taps anywhere on the center activate it.
                .frame(width: filled ? 32 : 16, height: filled ? 32 : 14)
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
    }
}

struct GlassCircleButton: View {
    let systemImage: String
    var pointSize: CGFloat = 16
    var diameter: CGFloat = 48
    var tint: Color = .white
    var glowing = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: pointSize, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: diameter, height: diameter)
                .glassCircle(glowing: glowing)
        }
        .buttonStyle(PressStyle())
    }
}

struct GlassCircleModifier: ViewModifier {
    var glowing = false

    func body(content: Content) -> some View {
        content
            .background(
                Circle().fill(Color.white.opacity(glowing ? 0.14 : 0.08))
            )
            .overlay(
                Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
            .overlay {
                if glowing {
                    Circle()
                        .strokeBorder(Color.blue.opacity(0.75), lineWidth: 1.5)
                        .blur(radius: 1.5)
                }
            }
            .shadow(color: glowing ? Color.blue.opacity(0.45) : Color.black.opacity(0.3),
                    radius: glowing ? 10 : 4, y: glowing ? 0 : 2)
    }
}

extension View {
    func glassCircle(glowing: Bool = false) -> some View {
        modifier(GlassCircleModifier(glowing: glowing))
    }
}

struct DarkBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.09, green: 0.10, blue: 0.12),
                                    Color(red: 0.05, green: 0.06, blue: 0.08)],
                           startPoint: .top, endPoint: .bottom)

            Circle()
                .fill(Color.blue.opacity(0.12))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: -80, y: -180)

            Circle()
                .fill(Color.cyan.opacity(0.08))
                .frame(width: 280, height: 280)
                .blur(radius: 90)
                .offset(x: 100, y: 260)
        }
        .ignoresSafeArea()
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
