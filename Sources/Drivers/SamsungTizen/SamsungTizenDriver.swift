import Foundation

final class SamsungTizenDriver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var channel: WebSocketChannel?
    private var connected = false

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        [.dpad, .pointer, .volume, .power, .channels, .playback, .apps]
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
        emit(.connecting)
        _ = try await openChannel()
        tvLog("Tizen pairing complete", subsystem: "tizen")
        emit(.connected)
    }

    private func openChannel() async throws -> String {
        let name = Data("TV Remote".utf8).base64EncodedString()
        var urlString = "ws://\(device.host):8001/api/v2/channels/samsung.remote.control?name=\(name)"
        if let token = storedCredentials.pairingToken {
            urlString += "&token=\(token)"
        }
        let channel = try await WebSocketChannel.connect(url: URL(string: urlString)!,
                                                         acceptSelfSigned: true)
        self.channel = channel

        var eventIterator = channel.events.makeAsyncIterator()
        while let event = await eventIterator.next() {
            switch event {
            case .text(let text):
                guard let data = text.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["event"] as? String == "ms.channel.connect",
                      let payload = object["data"] as? [String: Any] else { continue }
                let token = payload["token"] as? String
                if let token, token != storedCredentials.pairingToken {
                    storedCredentials.pairingToken = token
                    await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
                        sink?(credentials)
                    }
                }
                return token ?? storedCredentials.pairingToken ?? ""
            case .error(let message):
                channel.close()
                throw DriverError.connectionFailed(message)
            case .closed:
                throw DriverError.connectionFailed("ТВ закрыло канал")
            default:
                continue
            }
        }
        throw DriverError.connectionFailed("Нет ответа от ТВ")
    }

    func connect() async throws {
        emit(.connecting)
        do {
            _ = try await openChannel()
        } catch {
            if storedCredentials.pairingToken == nil {
                emit(.pairingRequired)
                throw DriverError.pairingFailed("Требуется разрешение на экране ТВ")
            }
            throw error
        }
        connected = true
        emit(.connected)
    }

    func disconnect() async {
        connected = false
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
                    "Time": Int(Date().timeIntervalSince1970 * 1000)
                ],
                "TypeOfRemote": "TouchRemote"
            ]
        ]))
    }

    func clickPointer() async throws {
        guard connected, let channel else { throw DriverError.connectionFailed("Нет соединения") }
        try await channel.send(text: Self.json([
            "method": "ms.remote.control",
            "params": [
                "Cmd": "Click",
                "TypeOfRemote": "TouchMouseRemote"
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
        guard connected else { throw DriverError.connectionFailed("Нет соединения") }
        for character in text.uppercased() {
            guard let keyCode = tizenCharacterKey(character) else {
                throw DriverError.unsupported("символ «\(character)»")
            }
            try await sendKeyCommand("Click", dataOfCmd: keyCode)
            try await Task.sleep(nanoseconds: 60_000_000)
        }
    }

    private func tizenCharacterKey(_ character: Character) -> String? {
        if character == " " { return "KEY_SPACE" }
        if character == "-" { return "KEY_DASH" }
        if character == "." { return "KEY_DOT" }
        if character.isNumber, let ascii = character.asciiValue {
            return "KEY_\(Character(UnicodeScalar(ascii)))"
        }
        if character.isLetter, let ascii = character.asciiValue, ascii >= 65, ascii <= 90 {
            return "KEY_\(character)"
        }
        return nil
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
