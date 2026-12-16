import Foundation

final class LGWebOSDriver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var controlChannel: WebSocketChannel?
    private var pointerChannel: WebSocketChannel?
    private var connected = false
    private var messageID = 0
    private var responseReaderTask: Task<Void, Never>?
    private let responseLock = NSLock()
    private var responseWaiters: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var responseTimeouts: [String: Task<Void, Never>] = [:]

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        var capabilities: Set<DriverCapability> = [
            .dpad, .textInput, .volume, .absoluteVolume, .power, .channels, .playback, .apps, .search
        ]
        if pointerChannel != nil { capabilities.insert(.pointer) }
        return capabilities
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

    private func nextID() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        messageID += 1
        return messageID
    }

    private var secureControlURL: URL? {
        URL(string: "wss://\(device.host):3001")
    }

    func pair(pinProvider: @escaping () async throws -> String) async throws {
        // Clear the saved client key for an explicit re-pair so webOS presents
        // a fresh approval request instead of silently reusing the old key.
        await disconnect()
        storedCredentials.clientKey = nil
        await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
            sink?(credentials)
        }

        emit(.connecting)
        _ = try await openRegistered()
        connected = true
        tvLog("webOS pairing complete", subsystem: "webos")
        emit(.connected)
    }

    private func openRegistered() async throws -> String {
        guard let secureURL = secureControlURL, secureURL.host != nil else {
            throw DriverError.connectionFailed("Некорректный адрес телевизора")
        }
        let candidates: [(URL, Bool)] = [(secureURL, true)]
        var lastError: Error = DriverError.connectionFailed("webOS WebSocket недоступен")

        for (url, secure) in candidates {
            var candidate: WebSocketChannel?
            do {
                let pinning = TLSPinning(allowsPairing: storedCredentials.clientKey == nil)
                let opened = try await WebSocketChannel.connect(url: url, pinning: pinning)
                candidate = opened
                if let clientKey = storedCredentials.clientKey {
                    try await opened.send(text: Self.json([
                        "type": "register",
                        "payload": ["client-key": clientKey]
                    ]))
                } else {
                    try await opened.send(text: Self.json([
                        "type": "register",
                        "payload": [
                            "forcePairing": false,
                            "manifest": [
                                "manifestVersion": 1,
                                "signing": "required",
                                "permissions": [
                                    "LAUNCH", "LAUNCH_WEBAPP", "APP_TO_APP",
                                    "CONTROL_AUDIO", "CONTROL_DISPLAY",
                                    "READ_CURRENT_CHANNEL", "READ_INSTALLED_APPS",
                                    "WRITE_NOTIFICATION_TOAST", "WRITE_SETTINGS", "READ_SETTINGS",
                                    "INPUT_POINTER", "INPUT_MEDIA_PLAYBACK", "INPUT_CONTROL_APPS"
                                ],
                                "permissionsPolldr": ["*"]
                            ]
                        ]
                    ]))
                }

                controlChannel = opened
                let clientKey = try await registerLoop(opened)
                try pinning.confirmPairing()
                if clientKey != storedCredentials.clientKey {
                    storedCredentials.clientKey = clientKey
                    await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
                        sink?(credentials)
                    }
                }
                startResponseReader(opened)
                return clientKey
            } catch {
                lastError = error
                candidate?.close()
                controlChannel = nil

                // A changed pinned certificate is a hard failure, not a reason
                // to silently fall back from TLS to plaintext.
                if secure,
                   KeychainStore.getString(account: "tls.pin.\(device.host.lowercased()).3001") != nil {
                    throw error
                }
            }
        }
        throw lastError
    }

    private func startResponseReader(_ channel: WebSocketChannel) {
        responseReaderTask?.cancel()
        responseReaderTask = Task { [weak self] in
            for await event in channel.events {
                guard let self else { return }
                switch event {
                case .text(let text):
                    guard let data = text.data(using: .utf8),
                          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let id = object["id"] as? String else { continue }
                    let payload = object["payload"] as? [String: Any] ?? [:]
                    if object["type"] as? String == "error" {
                        self.completeResponse(id: id, result: .failure(
                            .badResponse(payload["error"] as? String ?? "webOS request error")))
                    } else {
                        self.completeResponse(id: id, result: .success(payload))
                    }
                case .error(let message):
                    self.failPendingResponses(DriverError.connectionFailed(message))
                    if self.connected {
                        self.connected = false
                        self.emit(.failed(message))
                    }
                    return
                case .closed:
                    self.failPendingResponses(DriverError.connectionFailed("Канал webOS закрыт"))
                    if self.connected {
                        self.connected = false
                        self.emit(.disconnected)
                    }
                    return
                default:
                    continue
                }
            }
        }
    }

    private func completeResponse(id: String, result: Result<[String: Any], DriverError>) {
        responseLock.lock()
        let waiter = responseWaiters.removeValue(forKey: id)
        let timeout = responseTimeouts.removeValue(forKey: id)
        responseLock.unlock()
        timeout?.cancel()
        guard let waiter else { return }
        switch result {
        case .success(let payload): waiter.resume(returning: payload)
        case .failure(let error): waiter.resume(throwing: error)
        }
    }

    private func failPendingResponses(_ error: DriverError) {
        responseLock.lock()
        let waiters = Array(responseWaiters.values)
        let timeouts = Array(responseTimeouts.values)
        responseWaiters.removeAll()
        responseTimeouts.removeAll()
        responseLock.unlock()
        timeouts.forEach { $0.cancel() }
        waiters.forEach { $0.resume(throwing: error) }
    }

    private func registerLoop(_ channel: WebSocketChannel) async throws -> String {
        let handshakeTimeout = Task {
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                return
            }
            channel.close()
        }
        defer { handshakeTimeout.cancel() }

        for await event in channel.events {
            guard case .text(let text) = event else {
                if case .error(let message) = event {
                    throw DriverError.connectionFailed(message)
                }
                if case .closed = event {
                    throw DriverError.pairingFailed(
                        "Не получено подтверждение webOS. Разрешите подключение на экране телевизора и повторите попытку.")
                }
                continue
            }
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = object["type"] as? String else { continue }

            let payload = object["payload"] as? [String: Any] ?? [:]

            switch type {
            case "response" where payload["pairingType"] as? String == "PROMPT":
                emit(.pairingRequired)
            case "registered":
                if let key = payload["client-key"] as? String {
                    return key
                }
                throw DriverError.pairingFailed("ТВ не выдало client-key")
            case "error":
                let errorText = payload["error"] as? String ?? "unknown"
                throw DriverError.pairingFailed(errorText)
            default:
                continue
            }
        }
        throw DriverError.connectionFailed("Канал закрыт во время сопряжения")
    }

    func connect() async throws {
        guard storedCredentials.clientKey != nil, TLSPinning.hasRecord(host: device.host, port: 3001) else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Требуется подтверждение подключения на экране webOS")
        }
        emit(.connecting)
        if !(connected && controlChannel != nil) {
            _ = try await openRegistered()
            connected = true
        }
        if pointerChannel == nil {
            do {
                try await openPointerSocket()
            } catch {
                tvLog("Pointer socket setup failed: \(error.localizedDescription)", subsystem: "webos")
            }
        }
        emit(.connected)
    }

    private func openPointerSocket() async throws {
        guard controlChannel != nil else { return }
        let response = try await request(
            uri: "ssap://com.webos.service.networkinput/getPointerInputSocket",
            payload: [:])
        let socketPath = response["socketPath"] as? String
        guard let path = socketPath,
              let url = URL(string: path),
              url.scheme?.lowercased() == "wss",
              url.host?.lowercased() == device.host.lowercased(),
              url.user == nil, url.password == nil else {
            tvLog("Pointer socket unavailable", subsystem: "webos")
            return
        }
        let pointer = try await WebSocketChannel.connect(url: url, pinning: TLSPinning(previouslyPairedPort: 3001))
        pointerChannel = pointer
        tvLog("Pointer socket ready", subsystem: "webos")
    }



    func disconnect() async {
        connected = false
        pointerChannel?.close()
        pointerChannel = nil
        responseReaderTask?.cancel()
        responseReaderTask = nil
        controlChannel?.close()
        controlChannel = nil
        failPendingResponses(DriverError.connectionFailed("Соединение закрыто"))
        emit(.disconnected)
    }

    func press(_ key: RemoteKey) async throws {
        try await sendButton(webOSButtonName(key))
    }

    private func sendButton(_ name: String) async throws {
        guard connected, let channel = controlChannel else {
            throw DriverError.connectionFailed("Нет соединения")
        }
        try await channel.send(text: Self.json([
            "type": "button",
            "payload": ["name": name]
        ]))
    }

    func movePointer(dx: Float, dy: Float) async throws {
        guard let pointer = pointerChannel else {
            throw DriverError.unsupported("курсор недоступен")
        }
        try await pointer.send(text: Self.json([
            "type": "move",
            "dx": Int(dx.rounded()),
            "dy": Int(dy.rounded())
        ]))
    }

    func clickPointer() async throws {
        guard let pointer = pointerChannel else {
            throw DriverError.unsupported("курсор недоступен")
        }
        try await pointer.send(text: Self.json(["type": "click"]))
    }

    func scrollPointer(dx: Float, dy: Float) async throws {
        guard let pointer = pointerChannel else {
            throw DriverError.unsupported("курсор недоступен")
        }
        try await pointer.send(text: Self.json([
            "type": "scroll",
            "dx": Int(dx.rounded()),
            "dy": Int(dy.rounded())
        ]))
    }

    func setVolume(percent: Int) async throws {
        try await request(uri: "ssap://audio/setVolume", payload: ["volume": percent])
    }

    func powerToggle() async throws {
        try await sendButton("POWER")
    }

    func openSettings() async throws {
        // MENU opens the generic webOS menu on many models. The Settings app
        // has a stable webOS app ID and is already used by the app shortcuts.
        try await launchApp(.settings)
    }

    func launchApp(_ shortcut: AppShortcut) async throws {
        try await request(uri: "ssap://system.launcher/open", payload: ["id": shortcut.webOSAppID])
    }

    func sendText(_ text: String) async throws {
        try await request(uri: "ssap://com.webos.service.ime/registerRemoteKeyboard", payload: [:])
        try await request(uri: "ssap://com.webos.service.ime/insertText", payload: ["text": text])
    }

    func pressEnter() async throws {
        try await sendButton("ENTER")
    }

    func search(_ query: String) async throws {
        try await sendText(query)
        try await pressEnter()
    }

    @discardableResult
    private func request(uri: String, payload: [String: Any]) async throws -> [String: Any] {
        guard connected, let channel = controlChannel else {
            throw DriverError.connectionFailed("Нет соединения")
        }
        let requestID = String(nextID())
        return try await withCheckedThrowingContinuation { continuation in
            responseLock.lock()
            responseWaiters[requestID] = continuation
            responseLock.unlock()

            // Every outstanding SSAP request has a bounded lifetime. A TV that
            // silently drops a command must not leave the caller suspended forever.
            let timeoutTask = Task {
                do {
                    try await Task.sleep(nanoseconds: 12_000_000_000)
                    self.completeResponse(id: requestID, result: .failure(
                        .connectionFailed("Тайм-аут ответа webOS: \(uri)")))
                } catch {
                    return
                }
            }
            responseLock.lock()
            responseTimeouts[requestID] = timeoutTask
            responseLock.unlock()

            Task {
                do {
                    try await channel.send(text: Self.json([
                        "type": "request",
                        "id": requestID,
                        "uri": uri,
                        "payload": payload
                    ]))
                } catch {
                    self.completeResponse(id: requestID, result: .failure(
                        .connectionFailed(error.localizedDescription)))
                }
            }
        }
    }

    private func webOSButtonName(_ key: RemoteKey) -> String {
        switch key {
        case .volumeUp: return "VOLUMEUP"
        case .volumeDown: return "VOLUMEDOWN"
        case .mute: return "MUTE"
        case .channelUp: return "CHANNELUP"
        case .channelDown: return "CHANNELDOWN"
        case .home: return "HOME"
        case .back: return "BACK"
        case .menu: return "MENU"
        case .ok: return "ENTER"
        case .source: return "INPUT"
        case .info: return "INFO"
        case .search: return "SEARCH"
        case .up: return "UP"
        case .down: return "DOWN"
        case .left: return "LEFT"
        case .right: return "RIGHT"
        case .playPause: return "PLAY/PAUSE"
        case .stop: return "STOP"
        case .rewind: return "REWIND"
        case .fastForward: return "FF"
        case .power: return "POWER"
        }
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(data: data ?? Data(), encoding: .utf8) ?? "{}"
    }
}
