import Foundation

final class LGWebOSDriver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var controlChannel: WebSocketChannel?
    private var pointerChannel: WebSocketChannel?
    private var connected = false
    private var messageID = 0

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        [.dpad, .pointer, .textInput, .volume, .absoluteVolume, .power, .channels, .playback, .apps, .search]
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
        messageID += 1
        return messageID
    }

    private var controlURL: URL? {
        if let clientKey = storedCredentials.clientKey {
            return URL(string: "wss://\(device.host):3001?clientKey=\(clientKey)")
        }
        return URL(string: "ws://\(device.host):3000")
    }

    func pair(pinProvider: @escaping () async throws -> String) async throws {
        emit(.connecting)
        _ = try await openRegistered()
        tvLog("webOS pairing complete", subsystem: "webos")
        emit(.connected)
    }

    private func openRegistered() async throws -> String {
        let url = try requireURL()
        let channel: WebSocketChannel
        if let clientKey = storedCredentials.clientKey {
            channel = try await WebSocketChannel.connect(
                url: URL(string: "wss://\(device.host):3001")!, acceptSelfSigned: true)
            try await channel.send(text: Self.json([
                "type": "register",
                "payload": [
                    "client-key": clientKey
                ]
            ]))
        } else {
            channel = try await WebSocketChannel.connect(url: url, acceptSelfSigned: false)
            try await channel.send(text: Self.json([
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
        controlChannel = channel

        let clientKey = try await registerLoop(channel)
        if clientKey != storedCredentials.clientKey {
            storedCredentials.clientKey = clientKey
            await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
                sink?(credentials)
            }
        }
        return clientKey
    }

    private func registerLoop(_ channel: WebSocketChannel) async throws -> String {
        for await event in channel.events {
            guard case .text(let text) = event else {
                if case .error(let message) = event {
                    throw DriverError.connectionFailed(message)
                }
                if case .closed = event {
                    throw DriverError.connectionFailed("ТВ закрыло канал")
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
        emit(.connecting)
        _ = try await openRegistered()
        connected = true
        emit(.connected)
        try await openPointerSocket()
    }

    private func openPointerSocket() async throws {
        guard let channel = controlChannel else { return }
        let requestID = nextID()
        try await channel.send(text: Self.json([
            "type": "request",
            "id": String(requestID),
            "uri": "ssap://com.webos.service.networkinput/getPointerInputSocket"
        ]))
        let socketPath = try await waitForResponse(channel, id: String(requestID)) { payload in
            payload["socketPath"] as? String
        }
        guard let path = socketPath,
              let url = URL(string: path) else {
            tvLog("Pointer socket unavailable", subsystem: "webos")
            return
        }
        let pointer = try await WebSocketChannel.connect(url: url, acceptSelfSigned: true)
        pointerChannel = pointer
        tvLog("Pointer socket ready", subsystem: "webos")
    }

    private func waitForResponse<T>(_ channel: WebSocketChannel,
                                    id: String,
                                    extractor: @escaping ([String: Any]) -> T?) async throws -> T? {
        for await event in channel.events {
            guard case .text(let text) = event else { continue }
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["id"] as? String == id else { continue }
            let payload = object["payload"] as? [String: Any] ?? [:]
            if object["type"] as? String == "error" {
                throw DriverError.badResponse(payload["error"] as? String ?? "error")
            }
            return extractor(payload)
        }
        throw DriverError.connectionFailed("Канал закрыт")
    }

    func disconnect() async {
        connected = false
        pointerChannel?.close()
        pointerChannel = nil
        controlChannel?.close()
        controlChannel = nil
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
        let requestID = nextID()
        try await channel.send(text: Self.json([
            "type": "request",
            "id": String(requestID),
            "uri": uri,
            "payload": payload
        ]))
        return (try await waitForResponse(channel, id: String(requestID)) { $0 }) ?? [:]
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

    private func requireURL() throws -> URL {
        guard let url = controlURL else {
            throw DriverError.connectionFailed("Некорректный адрес ТВ")
        }
        return url
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(data: data ?? Data(), encoding: .utf8) ?? "{}"
    }
}
