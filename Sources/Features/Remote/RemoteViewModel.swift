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

    let device: TVDevice
    private(set) var driver: TVDeviceDriver?
    private var pinContinuation: CheckedContinuation<String, Error>?
    private var stateTask: Task<Void, Never>?
    private var pairingOperationInProgress = false
    private var retryPairing = false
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
        if retryPairing {
            await startPairingIfPossible()
        } else {
            await connectDriver()
        }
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
        guard !pairingOperationInProgress, !connectOperationInProgress else { return }
        pairingOperationInProgress = true
        defer { pairingOperationInProgress = false }
        guard let pairingDriver = driver as? PairingDriver else {
            phase = .failed("Этот драйвер не поддерживает сопряжение")
            return
        }
        phase = device.kind.pairingCodeLength > 0 ? .connecting : .pairingPrompt
        do {
            try await pairingDriver.pair(pinProvider: { [weak self] in
                guard let self else { throw DriverError.pairingFailed("Экран закрыт") }
                return try await self.requestPin()
            })
            retryPairing = false
            guard stateTask != nil, !Task.isCancelled else { return }
            lastAction = "Сопряжение выполнено"
            await connectDriver()
        } catch {
            retryPairing = true
            phase = .failed(error.localizedDescription)
        }
    }

    private func requestPin() async throws -> String {
        try Task.checkCancellation()
        guard stateTask != nil else { throw CancellationError() }
        return try await withCheckedThrowingContinuation { continuation in
            pinContinuation = continuation
            phase = .awaitingPin
        }
    }

    func submitPin(_ pin: String) {
        let normalized = device.kind.normalizedPairingCode(pin)
        guard !normalized.isEmpty, let continuation = pinContinuation else { return }
        pinContinuation = nil
        phase = .connecting
        continuation.resume(returning: normalized)
    }

    func cancelPin() {
        guard let continuation = pinContinuation else { return }
        pinContinuation = nil
        phase = .failed("Сопряжение отменено")
        continuation.resume(throwing: DriverError.pairingFailed("Отменено пользователем"))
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
            if !pairingOperationInProgress && !retryPairing { phase = .idle }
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
                if Self.shouldReconnect(after: error, connectionState: driver.state) {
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
            var textSent = text.isEmpty
            do {
                if !textSent {
                    try await driver.sendText(text)
                    textSent = true
                }
                try await Self.sendTextAndSubmit("", pressEnter: pressEnter, using: driver)
                lastAction = text.isEmpty ? "Enter отправлен" : "Текст отправлен"
            } catch {
                // Some Android TV sets close an idle Remote v2 socket while
                // the browser is open. Do not resend text after a successful write.
                if Self.shouldReconnect(after: error, connectionState: driver.state) {
                    do {
                        tvLog("Text input found a stale session; reconnecting once", subsystem: "remote")
                        try await driver.connect()
                        try await Self.sendTextAndSubmit(textSent ? "" : text, pressEnter: pressEnter, using: driver)
                        lastAction = text.isEmpty ? "Enter отправлен" : "Текст отправлен"
                    } catch {
                        lastAction = "Не удалось отправить текст: \(error.localizedDescription)"
                    }
                } else {
                    lastAction = error.localizedDescription
                }
            }
        }
    }

    private static func sendTextAndSubmit(
        _ text: String,
        pressEnter: Bool,
        using driver: TVDeviceDriver
    ) async throws {
        if !text.isEmpty {
            try await driver.sendText(text)
        }
        if pressEnter {
            try await Task.sleep(nanoseconds: 400_000_000)
            try await driver.pressEnter()
        }
    }

    func openSettings() {
        runRemoteAction("Настройки") { try await $0.openSettings() }
    }

    func openTCLSettings() {
        runRemoteAction("Настройки Thomson / TCL") {
            try await ($0 as? AndroidTVRemote2Driver)?.openTCLSettings()
        }
    }

    private func runRemoteAction(_ title: String, operation: @escaping (TVDeviceDriver) async throws -> Void) {
        guard let driver else { return }
        Task {
            do {
                try await operation(driver)
                lastAction = title
            } catch {
                let message = error.localizedDescription
                // A TV may close an idle Remote v2 session around a system
                // transition. Recover the control channel once and retry the
                // settings key, instead of leaving the user to reconnect.
                if Self.shouldReconnect(after: error, connectionState: driver.state) {
                    do {
                        tvLog("Remote action found a stale session; reconnecting once", subsystem: "remote")
                        try await driver.connect()
                        try await operation(driver)
                        lastAction = title
                    } catch {
                        lastAction = "Не удалось выполнить «\(title)»: \(error.localizedDescription)"
                    }
                } else {
                    lastAction = message
                }
            }
        }
    }

    static func shouldReconnect(after error: Error, connectionState: ConnectionState) -> Bool {
        // Drivers mark their state failed/disconnected when the transport drops.
        // Also recognize common Network.framework / URLSession errors, whose
        // localized descriptions are not consistently Russian across iOS.
        if !connectionState.isUsable { return true }
        let message = error.localizedDescription.lowercased()
        let transportHints = [
            "нет соединения", "connection", "socket", "network",
            "closed", "disconnected", "timed out", "timeout",
            "соедин", "отключ", "сокет", "сеть", "истекло время"
        ]
        return transportHints.contains { message.contains($0) }
    }

    func voiceSearch(_ query: String) {
        // Dictation belongs in the TV's currently focused input. Sending the
        // SEARCH key first would leave a browser field and open global search.
        submitText(query, pressEnter: false)
    }

    func resetTLSTrust() async {
        await driver?.disconnect()
        store.resetTLSTrust(for: device)
        retryPairing = true
        phase = .idle
        lastAction = "Доверие к сертификату сброшено. Подключитесь заново."
    }

    func stop() {
        stateTask?.cancel()
        stateTask = nil
        pinContinuation?.resume(throwing: DriverError.pairingFailed("Экран закрыт"))
        pinContinuation = nil
        Task { await driver?.disconnect() }
    }
}
