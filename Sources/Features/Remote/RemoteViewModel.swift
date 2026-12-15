import Foundation
import SwiftUI

@MainActor
final class RemoteViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case connected
        case awaitingPin
        case pairingPrompt
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var inputMode: TouchpadMode = .touchpad
    @Published var volumePercent: Int?
    @Published var lastAction: String = ""
    @Published private(set) var isSleepTimerActive = false
    private var sleepTimerTask: Task<Void, Never>?

    let device: TVDevice
    private(set) var driver: TVDeviceDriver?
    private var pinContinuation: CheckedContinuation<String, Error>?
    private var stateTask: Task<Void, Never>?
    private var pairingOperationInProgress = false
    private var connectOperationInProgress = false
    private let store = DeviceStore.shared

    var showsPointer: Bool {
        driver?.capabilities.contains(.pointer) ?? false
    }

    var hasTextInput: Bool {
        driver?.capabilities.contains(.textInput) ?? false
    }

    var hasAbsoluteVolume: Bool {
        driver?.capabilities.contains(.absoluteVolume) ?? false
    }

    var hasApps: Bool {
        driver?.capabilities.contains(.apps) ?? false
    }

    var hasChannels: Bool {
        driver?.capabilities.contains(.channels) ?? false
    }

    var hasPlayback: Bool {
        driver?.capabilities.contains(.playback) ?? false
    }

    init(device: TVDevice) {
        self.device = device
    }

    func start() async {
        guard driver == nil else { return }
        let credentials = store.credentials(for: device)
        let driver = DriverRegistry.makeDriver(device: device, credentials: credentials)
        self.driver = driver
        driver.credentialsSink = { [weak self] updated in
            Task { @MainActor in
                guard let self else { return }
                self.store.updateCredentials(for: self.device) { target in
                    target = updated
                }
            }
        }
        stateTask = Task { [weak self] in
            guard let self else { return }
            for await state in driver.stateStream {
                self.syncPhase(state)
            }
        }
        await connect()
    }

    func connect() async {
        guard !pairingOperationInProgress else { return }
        await connectDriver()
    }

    private func connectDriver() async {
        guard let driver, !connectOperationInProgress else { return }
        connectOperationInProgress = true
        phase = .connecting
        do {
            try await driver.connect()
            lastAction = "Подключено"
            connectOperationInProgress = false
        } catch {
            connectOperationInProgress = false
            if case .pairingRequired = driver.state {
                await startPairingIfPossible()
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func pair() async {
        await startPairingIfPossible()
    }

    private func startPairingIfPossible() async {
        guard !pairingOperationInProgress else { return }
        pairingOperationInProgress = true
        defer { pairingOperationInProgress = false }
        guard let pairingDriver = driver as? PairingDriver else {
            phase = .failed("Этот драйвер не поддерживает сопряжение")
            return
        }
        phase = device.kind == .androidTV2 || device.kind == .androidTVLegacy ? .awaitingPin : .pairingPrompt
        do {
            try await pairingDriver.pair(pinProvider: { [weak self] in
                guard let self else { throw DriverError.pairingFailed("Экран закрыт") }
                return try await self.requestPin()
            })
            lastAction = "Сопряжение выполнено"
            await connectDriver()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func requestPin() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            pinContinuation = continuation
            phase = .awaitingPin
        }
    }

    func submitPin(_ pin: String) {
        let normalized = device.kind.normalizedPairingCode(pin)
        guard normalized.count == device.kind.pairingCodeLength else { return }
        phase = .connecting
        pinContinuation?.resume(returning: normalized)
        pinContinuation = nil
    }

    func cancelPin() {
        phase = .failed("Сопряжение отменено")
        pinContinuation?.resume(throwing: DriverError.pairingFailed("Отменено пользователем"))
        pinContinuation = nil
    }

    private func syncPhase(_ state: ConnectionState) {
        switch state {
        case .connected:
            phase = .connected
        case .connecting:
            if !pairingOperationInProgress { phase = .connecting }
        case .pairingRequired:
            if !pairingOperationInProgress { phase = .failed("Требуется сопряжение") }
        case .failed(let message):
            if !pairingOperationInProgress { phase = .failed(message) }
        case .disconnected:
            if !pairingOperationInProgress { phase = .idle }
        case .idle:
            break
        }
    }

    func press(_ key: RemoteKey) {
        guard let driver else { return }
        lastAction = key.label
        Task {
            do {
                try await driver.press(key)
            } catch {
                // A TV may close an idle Remote v2 session. Re-negotiate once
                // and retry the user's key rather than leaving the remote unusable.
                if error.localizedDescription.localizedCaseInsensitiveContains("Нет соединения") {
                    do {
                        tvLog("Key command found a stale session; reconnecting once", subsystem: "remote")
                        try await driver.connect()
                        try await driver.press(key)
                        lastAction = key.label
                        return
                    } catch {
                        lastAction = "Не удалось восстановить соединение: \(error.localizedDescription)"
                        return
                    }
                }
                lastAction = error.localizedDescription
            }
        }
    }

    func release(_ key: RemoteKey) {
        guard let driver else { return }
        Task { try? await driver.release(key) }
    }

    func movePointer(dx: Float, dy: Float) {
        guard let driver else { return }
        Task {
            do {
                try await driver.movePointer(dx: dx, dy: dy)
            } catch {
                lastAction = error.localizedDescription
            }
        }
    }

    func clickPointer() {
        guard let driver else { return }
        Task { try? await driver.clickPointer() }
    }

    func scrollPointer(dx: Float, dy: Float) {
        guard let driver else { return }
        Task { try? await driver.scrollPointer(dx: dx, dy: dy) }
    }

    func setVolume(percent: Int) {
        volumePercent = percent
        guard let driver else { return }
        Task {
            do {
                try await driver.setVolume(percent: percent)
            } catch {
                lastAction = error.localizedDescription
            }
        }
    }

    func launchApp(_ shortcut: AppShortcut) {
        guard let driver else { return }
        lastAction = shortcut.name
        Task {
            do {
                try await driver.launchApp(shortcut)
            } catch {
                lastAction = error.localizedDescription
            }
        }
    }

    func submitText(_ text: String, pressEnter: Bool) {
        guard let driver, !text.isEmpty || pressEnter else { return }
        Task {
            do {
                if !text.isEmpty {
                    try await driver.sendText(text)
                }
                if pressEnter {
                    try await Task.sleep(nanoseconds: 400_000_000)
                    try await driver.pressEnter()
                }
                lastAction = text.isEmpty ? "Enter отправлен" : "Текст отправлен"
            } catch {
                lastAction = error.localizedDescription
            }
        }
    }

    func openSettings() {
        runRemoteAction("Настройки") { try await $0.openSettings() }
    }

    func startSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        isSleepTimerActive = true
        lastAction = "Таймер сна: \(minutes) мин."
        sleepTimerTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
                guard let self, !Task.isCancelled, let driver = self.driver else { return }
                try await driver.powerToggle()
                self.lastAction = "Телевизор выключен по таймеру сна"
                self.isSleepTimerActive = false
                self.sleepTimerTask = nil
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.lastAction = "Не удалось выполнить таймер: \(error.localizedDescription)"
                self.isSleepTimerActive = false
                self.sleepTimerTask = nil
            }
        }
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        isSleepTimerActive = false
        lastAction = "Таймер сна отменён"
    }

    func requestScreenOff() {
        lastAction = "Выключение только экрана зависит от модели ТВ и пока не поддерживается этим драйвером"
    }

    private func runRemoteAction(_ title: String, operation: @escaping (TVDeviceDriver) async throws -> Void) {
        guard let driver else { return }
        Task {
            do {
                try await operation(driver)
                lastAction = title
            } catch {
                lastAction = error.localizedDescription
            }
        }
    }

    func voiceSearch(_ query: String) {
        guard let driver, !query.isEmpty else { return }
        Task {
            do {
                try await driver.search(query)
                lastAction = "Поиск: \(query)"
            } catch {
                lastAction = error.localizedDescription
            }
        }
    }

    func resetTLSTrust() async {
        await driver?.disconnect()
        store.resetTLSTrust(for: device)
        phase = .idle
        lastAction = "Доверие к сертификату сброшено. Подключитесь заново."
    }

    func stop() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        isSleepTimerActive = false
        stateTask?.cancel()
        pinContinuation?.resume(throwing: DriverError.pairingFailed("Экран закрыт"))
        pinContinuation = nil
        Task { await driver?.disconnect() }
    }
}
