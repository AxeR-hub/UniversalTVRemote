import Foundation

final class SamsungTizenDriver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var channel: WebSocketChannel?
    private var eventReaderTask: Task<Void, Never>?
    private var connected = false

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        [.dpad, .pointer, .textInput, .volume, .power, .channels, .playback, .apps]
    }

    init(device: TVDevice, credentials: DriverCredentials) {
        self.device = device
        self.storedCredentials = credentials
        var continuation: AsyncStream<ConnectionState>.Continuation?
        stateStream = AsyncStream { continuation = $0 }
        self.stateContinuation = continuation
    }

    private func emit(_ newState: ConnectionState) {
        stateLock.lock()
        state = newState
        stateLock.unlock()
        stateContinuation?.yield(newState)
    }

    func pair(pinProvider: @escaping () async throws -> String) async throws {
        // Explicit re-pairing must not reuse a previously saved Samsung token;
        // otherwise the TV may silently accept the old identity without showing
        // its approval prompt.
        await disconnect()
        storedCredentials.pairingToken = nil
        await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
            sink?(credentials)
        }

        emit(.connecting)
        _ = try await openChannel()
        connected = true
        if let channel { startEventReader(channel) }
        tvLog("Tizen pairing complete", subsystem: "tizen")
        emit(.connected)
    }

    private func openChannel() async throws -> String {
        let name = Data("TV Remote".utf8).base64EncodedString()
        var candidates: [URL] = []
        let secure = "wss://\(device.host):8002/api/v2/channels/samsung.remote.control?name=\(name)"
        guard let secureURL = URL(string: secure), secureURL.host != nil else {
            throw DriverError.connectionFailed("Некорректный адрес телевизора")
        }
        candidates = [secureURL]
        if let token = storedCredentials.pairingToken {
            candidates = candidates.map { url in
                guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
                components.queryItems = (components.queryItems ?? []) + [
                    URLQueryItem(name: "token", value: token)
                ]
                return components.url ?? url
            }
        }

        var lastError: Error = DriverError.connectionFailed("Samsung WebSocket недоступен")
        for url in candidates {
            do {
                let pinning = TLSPinning(allowsPairing: storedCredentials.pairingToken == nil)
                let opened = try await WebSocketChannel.connect(url: url, pinning: pinning)
                self.channel = opened
                var eventIterator = opened.events.makeAsyncIterator()
                let handshakeTimeout = Task {
                    do {
                        try await Task.sleep(nanoseconds: 30_000_000_000)
                    } catch {
                        return
                    }
                    opened.close()
                }
                defer { handshakeTimeout.cancel() }
                while let event = await eventIterator.next() {
                    switch event {
                    case .text(let text):
                        guard let data = text.data(using: .utf8),
                              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              object["event"] as? String == "ms.channel.connect",
                              let payload = object["data"] as? [String: Any] else { continue }
                        let token = payload["token"] as? String
                        if storedCredentials.pairingToken == nil {
                            guard let token, !token.isEmpty else {
                                throw DriverError.pairingFailed("Samsung не подтвердил сопряжение токеном")
                            }
                            try pinning.confirmPairing()
                        }
                        if let token, token != storedCredentials.pairingToken {
                            storedCredentials.pairingToken = token
                            await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
                                sink?(credentials)
                            }
                        }
                        return token ?? storedCredentials.pairingToken ?? ""
                    case .error(let message):
                        lastError = DriverError.connectionFailed(message)
                        opened.close()
                        self.channel = nil
                        throw lastError
                    case .closed:
                        lastError = DriverError.pairingFailed("Не получено подтверждение Samsung. Разрешите подключение на экране телевизора и повторите попытку.")
                        self.channel = nil
                        throw lastError
                    default:
                        continue
                    }
                }
                opened.close()
                self.channel = nil
                lastError = DriverError.connectionFailed("Нет ответа от ТВ")
            } catch {
                lastError = error
                self.channel?.close()
                self.channel = nil

                // Once a secure certificate has been pinned, never silently
                // downgrade to the unencrypted port after a certificate change.
                if url.scheme == "wss",
                   KeychainStore.getString(account: "tls.pin.\(device.host.lowercased()).8002") != nil {
                    throw error
                }
            }
        }
        throw lastError
    }

    func connect() async throws {
        if connected, channel != nil { return }
        guard storedCredentials.pairingToken != nil, TLSPinning.hasRecord(host: device.host, port: 8002) else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Требуется разрешение на экране Samsung TV")
        }
        emit(.connecting)
        do {
            _ = try await openChannel()
        } catch {
            if error.localizedDescription.contains("Сертификат телевизора изменился") {
                throw error
            }
            if storedCredentials.pairingToken == nil {
                emit(.pairingRequired)
                throw DriverError.pairingFailed("Требуется разрешение на экране ТВ")
            }
            throw error
        }
        connected = true
        if let channel { startEventReader(channel) }
        emit(.connected)
    }

    private func startEventReader(_ channel: WebSocketChannel) {
        eventReaderTask?.cancel()
        eventReaderTask = Task { [weak self] in
            for await event in channel.events {
                guard let self else { return }
                switch event {
                case .error(let message):
                    guard self.channel === channel else { return }
                    self.connected = false
                    self.channel = nil
                    self.emit(.failed(message))
                    return
                case .closed:
                    guard self.channel === channel else { return }
                    self.connected = false
                    self.channel = nil
                    self.emit(.disconnected)
                    return
                default:
                    continue
                }
            }
        }
    }

    func disconnect() async {
        connected = false
        eventReaderTask?.cancel()
        eventReaderTask = nil
        channel?.close()
        channel = nil
        emit(.disconnected)
    }

    func press(_ key: RemoteKey) async throws {
        try await sendKeyCommand("Click", dataOfCmd: tizenKeyName(key))
    }

    func release(_ key: RemoteKey) async throws {
        try await sendKeyCommand("Release", dataOfCmd: tizenKeyName(key))
    }

    private func sendKeyCommand(_ cmd: String, dataOfCmd: String) async throws {
        guard connected, let channel else { throw DriverError.connectionFailed("Нет соединения") }
        try await channel.send(text: Self.json([
            "method": "ms.remote.control",
            "params": [
                "Cmd": cmd,
                "DataOfCmd": dataOfCmd,
                "Option": "false",
                "TypeOfRemote": "SendRemoteKey"
            ]
        ]))
    }

    func movePointer(dx: Float, dy: Float) async throws {
        guard connected, let channel else { throw DriverError.connectionFailed("Нет соединения") }
        let position = pointerPosition(dx: dx, dy: dy)
        try await channel.send(text: Self.json([
            "method": "ms.remote.control",
            "params": [
                "Cmd": "Move",
                "Position": [
                    "x": Int(position.x),
                    "y": Int(position.y),
                    "Time": "0"
                ],
                "TypeOfRemote": "ProcessMouseDevice"
            ]
        ]))
    }

    func clickPointer() async throws {
        guard connected, let channel else { throw DriverError.connectionFailed("Нет соединения") }
        try await channel.send(text: Self.json([
            "method": "ms.remote.control",
            "params": [
                "Cmd": "LeftClick",
                "TypeOfRemote": "ProcessMouseDevice"
            ]
        ]))
    }

    private var pointerX: Float = 540
    private var pointerY: Float = 540

    private func pointerPosition(dx: Float, dy: Float) -> (x: Float, y: Float) {
        pointerX = min(max(pointerX + dx, 0), 1920)
        pointerY = min(max(pointerY + dy, 0), 1080)
        return (pointerX, pointerY)
    }

    func setVolume(percent: Int) async throws {
        throw DriverError.unsupported("точная громкость — используйте Vol + / Vol −")
    }

    func powerToggle() async throws {
        try await sendKeyCommand("Click", dataOfCmd: "KEY_POWER")
    }

    func openSettings() async throws {
        // KEY_SETTINGS opens the system settings panel; KEY_MENU may only
        // display a contextual menu on newer Tizen models.
        try await openQuickSettings()
    }

    func openQuickSettings() async throws {
        try await sendKeyCommand("Click", dataOfCmd: "KEY_SETTINGS")
    }

    func launchApp(_ shortcut: AppShortcut) async throws {
        guard connected, let channel else { throw DriverError.connectionFailed("Нет соединения") }
        try await channel.send(text: Self.json([
            "method": "ms.channel.emit",
            "params": [
                "event": "ed.apps.launch",
                "to": "host",
                "data": [
                    "appId": shortcut.tizenAppID,
                    "action_type": "NATIVE_LAUNCH"
                ]
            ]
        ]))
    }

    func sendText(_ text: String) async throws {
        guard connected, let channel else { throw DriverError.connectionFailed("Нет соединения") }
        guard !text.isEmpty else { return }
        // Tizen's remote IME accepts UTF-8 text encoded as base64. This supports
        // Cyrillic and other Unicode characters instead of synthesizing ASCII keys.
        let encoded = Data(text.utf8).base64EncodedString()
        try await channel.send(text: Self.json([
            "method": "ms.remote.control",
            "params": [
                "Cmd": encoded,
                "DataOfCmd": "base64",
                "TypeOfRemote": "SendInputString"
            ]
        ]))
        try await channel.send(text: Self.json([
            "method": "ms.remote.control",
            "params": ["TypeOfRemote": "SendInputEnd"]
        ]))
    }

    private func tizenKeyName(_ key: RemoteKey) -> String {
        switch key {
        case .volumeUp: return "KEY_VOLUP"
        case .volumeDown: return "KEY_VOLDOWN"
        case .mute: return "KEY_MUTE"
        case .channelUp: return "KEY_CHUP"
        case .channelDown: return "KEY_CHDOWN"
        case .home: return "KEY_HOME"
        case .back: return "KEY_RETURN"
        case .menu: return "KEY_MENU"
        case .ok: return "KEY_ENTER"
        case .source: return "KEY_SOURCE"
        case .info: return "KEY_INFO"
        case .search: return "KEY_SEARCH"
        case .up: return "KEY_UP"
        case .down: return "KEY_DOWN"
        case .left: return "KEY_LEFT"
        case .right: return "KEY_RIGHT"
        case .playPause: return "KEY_PLAY_BACK"
        case .stop: return "KEY_STOP"
        case .rewind: return "KEY_REWIND"
        case .fastForward: return "KEY_FF"
        case .power: return "KEY_POWER"
        }
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(data: data ?? Data(), encoding: .utf8) ?? "{}"
    }
}
