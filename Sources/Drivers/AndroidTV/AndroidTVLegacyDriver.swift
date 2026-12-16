import CryptoKit
import Foundation
import Security

final class AndroidTVLegacyDriver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var socket: TLSSocketConnection?
    private var commandReader: LegacyV1FrameReader?
    private var connected = false
    private let clientName: String

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        [.dpad, .power, .playback]
    }

    init(device: TVDevice, credentials: DriverCredentials) {
        self.device = device
        self.storedCredentials = credentials
        self.clientName = "TVRemote-" + String(UUID().uuidString.prefix(6))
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

    private func currentIdentity() throws -> (identity: SecIdentity, certificateID: String) {
        if let certID = storedCredentials.certificateID,
           KeychainStore.loadPrivateKey(tag: "key.\(certID)") != nil,
           let certData = KeychainStore.getData(account: "cert.\(certID)"),
           let certificate = SecCertificateCreateWithData(nil, certData as CFData),
           let identity = try? SelfSignedCertificate.identity(certificate: certificate, privateKeyTag: "key.\(certID)") {
            return (identity, certID)
        }

        let certificateID = UUID().uuidString
        let (identity, certificateData) = try SelfSignedCertificate.createIdentity(
            commonName: clientName,
            keyTag: "key.\(certificateID)"
        )
        do {
            try KeychainStore.setData(certificateData, account: "cert.\(certificateID)")
        } catch {
            KeychainStore.removeCertificate(data: certificateData)
            KeychainStore.deletePrivateKey(tag: "key.\(certificateID)")
            throw error
        }
        storedCredentials.certificateID = certificateID
        return (identity, certificateID)
    }

    func pair(pinProvider: @escaping () async throws -> String) async throws {
        let (identity, certificateID) = try currentIdentity()
        guard let certificateData = KeychainStore.getData(account: "cert.\(certificateID)"),
              let clientCertificate = SecCertificateCreateWithData(nil, certificateData as CFData) else {
            throw DriverError.pairingFailed("Не удалось загрузить клиентский сертификат")
        }

        await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
            sink?(credentials)
        }

        emit(.connecting)
        let pinning = TLSPinning(allowsPairing: true)
        let socket = TLSSocketConnection(host: device.host, port: 6467, identity: identity, pinning: pinning)
        let reader = LegacyV1FrameReader(makeJSONFrameStream(socket: socket))
        socket.start()

        do {
            try await socket.send(AndroidTVLegacyMessages.pairingRequest(clientName: clientName))
            _ = try await receiveJSON(reader, expectedType: 11, step: "PairingRequestAck")

            try await socket.send(AndroidTVLegacyMessages.options())
            _ = try await receiveJSON(reader, expectedType: 20, step: "Options")

            try await socket.send(AndroidTVLegacyMessages.configuration())
            _ = try await receiveJSON(reader, expectedType: 31, step: "ConfigurationAck")

            guard let serverCertificate = socket.peerCertificate else {
                throw DriverError.pairingFailed("Телевизор не предоставил TLS-сертификат")
            }

            let pin = try await pinProvider()
            let secret = try AndroidTVLegacyMessages.pairingSecret(
                clientCertificate: clientCertificate,
                serverCertificate: serverCertificate,
                pin: pin
            )
            try await socket.send(AndroidTVLegacyMessages.secret(secret))
            _ = try await receiveJSON(reader, expectedType: 41, step: "SecretAck")
            try pinning.confirmPairing()
        } catch {
            socket.close()
            emit(.disconnected)
            throw error
        }

        socket.close()
        emit(.idle)
    }

    func connect() async throws {
        guard TLSPinning.hasRecord(host: device.host, port: 6467) ||
              TLSPinning.hasRecord(host: device.host, port: 6466) else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Выполните сопряжение, чтобы подтвердить сертификат ТВ")
        }
        guard let certID = storedCredentials.certificateID,
              KeychainStore.loadPrivateKey(tag: "key.\(certID)") != nil,
              let certificateData = KeychainStore.getData(account: "cert.\(certID)"),
              let certificate = SecCertificateCreateWithData(nil, certificateData as CFData),
              let identity = try? SelfSignedCertificate.identity(certificate: certificate, privateKeyTag: "key.\(certID)") else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Нет сохранённого сертификата — выполните сопряжение")
        }

        emit(.connecting)
        let socket = TLSSocketConnection(host: device.host, port: 6466, identity: identity,
                                         pinning: TLSPinning(previouslyPairedPort: 6467))
        let reader = LegacyV1FrameReader(makeCommandFrameStream(socket: socket) { [weak self] message in
            guard let self else { return }
            if self.connected {
                self.connected = false
                self.emit(.failed(message))
            }
        })
        self.socket = socket
        self.commandReader = reader
        socket.start()

        do {
            try await sendConfiguration(socket: socket, reader: reader)
            connected = true
            emit(.connected)
        } catch {
            connected = false
            socket.close()
            self.socket = nil
            self.commandReader = nil
            emit(.disconnected)
            throw error
        }
    }

    func disconnect() async {
        connected = false
        commandReader = nil
        socket?.close()
        socket = nil
        emit(.disconnected)
    }

    func press(_ key: RemoteKey) async throws {
        guard connected, let socket, let commandReader else {
            throw DriverError.connectionFailed("Нет соединения")
        }
        try await sendConfiguration(socket: socket, reader: commandReader)
        try await socket.send(AndroidTVLegacyMessages.key(code: AndroidTVKeyCode.code(for: key), down: true))
        try await Task.sleep(nanoseconds: 100_000_000)
        try await socket.send(AndroidTVLegacyMessages.key(code: AndroidTVKeyCode.code(for: key), down: false))
    }

    func release(_ key: RemoteKey) async throws {
        // The v1 command protocol sends a complete press/release pair in press(_:).
    }

    func sendText(_ text: String) async throws {
        throw DriverError.unsupported("ввод текста на Android TV Remote v1")
    }

    func powerToggle() async throws {
        try await press(.power)
    }

    func openSettings() async throws {
        try await press(.menu)
    }

    func launchApp(_ shortcut: AppShortcut) async throws {
        throw DriverError.unsupported("запуск приложений на Android TV Remote v1")
    }

    private func sendConfiguration(socket: TLSSocketConnection,
                                   reader: LegacyV1FrameReader) async throws {
        try await socket.send(AndroidTVLegacyMessages.commandConfiguration)
        let acknowledgement = try await reader.next(
            timeout: 10,
            timeoutMessage: "Тайм-аут конфигурации legacy-пульта"
        )
        let bytes = [UInt8](acknowledgement)
        guard bytes.count >= 4, bytes[0] == 1, bytes[1] == 7 else {
            throw DriverError.badResponse("Android TV Remote v1 не подтвердил конфигурацию")
        }
        _ = try await reader.next(timeout: 10, timeoutMessage: "Нет второго ответа legacy-пульта")
        _ = try await reader.next(timeout: 10, timeoutMessage: "Нет третьего ответа legacy-пульта")
    }

    private func receiveJSON(_ reader: LegacyV1FrameReader,
                             expectedType: Int,
                             step: String) async throws -> [String: Any] {
        let data = try await reader.next(timeout: 10, timeoutMessage: "Тайм-аут: \(step)")
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? Int,
              let status = object["status"] as? Int else {
            throw DriverError.badResponse("Некорректный JSON-ответ Android TV Remote v1")
        }
        guard status == 200 else {
            throw DriverError.pairingFailed("Android TV Remote v1 вернул статус \(status)")
        }
        guard type == expectedType else {
            throw DriverError.badResponse("Ожидался ответ \(expectedType), получен \(type)")
        }
        return object["payload"] as? [String: Any] ?? [:]
    }

    private func makeJSONFrameStream(socket: TLSSocketConnection) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let parser = LegacyV1JSONMessageStream()
            let task = Task {
                for await event in socket.events {
                    switch event {
                    case .connected:
                        break
                    case .data(let data):
                        for frame in parser.append(data) {
                            continuation.yield(frame)
                        }
                    case .error(let message):
                        continuation.finish(throwing: DriverError.connectionFailed(message))
                        return
                    case .closed:
                        continuation.finish(throwing: DriverError.connectionFailed("Канал сопряжения закрыт"))
                        return
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private func makeCommandFrameStream(
        socket: TLSSocketConnection,
        onFailure: @escaping @Sendable (String) -> Void
    ) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let parser = LegacyV1CommandMessageStream()
            let task = Task {
                for await event in socket.events {
                    switch event {
                    case .connected:
                        break
                    case .data(let data):
                        for frame in parser.append(data) {
                            continuation.yield(frame)
                        }
                    case .error(let message):
                        onFailure(message)
                        continuation.finish(throwing: DriverError.connectionFailed(message))
                        return
                    case .closed:
                        onFailure("Соединение Android TV Remote v1 закрыто")
                        continuation.finish(throwing: DriverError.connectionFailed("Соединение закрыто"))
                        return
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

enum AndroidTVLegacyMessages {
    static func jsonFrame(type: Int, payload: [String: Any]) throws -> Data {
        let message: [String: Any] = [
            "protocol_version": 1,
            "payload": payload,
            "type": type,
            "status": 200
        ]
        let body = try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys])
        guard body.count <= 1_000_000 else {
            throw DriverError.badResponse("Слишком большое сообщение сопряжения")
        }
        var length = UInt32(body.count).bigEndian
        var frame = Data()
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(body)
        return frame
    }

    static func pairingRequest(clientName: String) throws -> Data {
        try jsonFrame(type: 10, payload: [
            "service_name": "androidtvremote",
            "client_name": clientName
        ])
    }

    static func options() throws -> Data {
        let encoding: [String: Any] = ["symbol_length": 4, "type": 3]
        return try jsonFrame(type: 20, payload: [
            "output_encodings": [encoding],
            "input_encodings": [encoding],
            "preferred_role": 1
        ])
    }

    static func configuration() throws -> Data {
        try jsonFrame(type: 30, payload: [
            "encoding": ["symbol_length": 4, "type": 3],
            "client_role": 1
        ])
    }

    static func secret(_ base64Secret: String) throws -> Data {
        try jsonFrame(type: 40, payload: ["secret": base64Secret])
    }

    static func pairingSecret(clientCertificate: SecCertificate,
                              serverCertificate: SecCertificate,
                              pin: String) throws -> String {
        let code = pin.uppercased()
        guard code.count == 4,
              code.allSatisfy({ $0.isASCII && (("0"..."9").contains($0) || ("A"..."F").contains($0)) }),
              let checksum = UInt8(String(code.prefix(2)), radix: 16) else {
            throw DriverError.pairingFailed("Код legacy-сопряжения должен содержать 4 шестнадцатеричных символа")
        }

        let client = try SelfSignedCertificate.rsaPublicKeyNumbers(from: clientCertificate)
        let server = try SelfSignedCertificate.rsaPublicKeyNumbers(from: serverCertificate)
        let digest = try secretDigest(
            pin: code,
            clientModulus: client.modulus,
            serverModulus: server.modulus
        )
        guard digest.first == checksum else {
            throw DriverError.pairingFailed("Контрольная часть кода не совпала. Проверьте код на экране ТВ.")
        }
        return Data(digest).base64EncodedString()
    }

    static func secretDigest(pin: String,
                              clientModulus: [UInt8],
                              serverModulus: [UInt8]) throws -> [UInt8] {
        let code = pin.uppercased()
        guard code.count == 4,
              code.allSatisfy({ $0.isASCII && (("0"..."9").contains($0) || ("A"..."F").contains($0)) }),
              let nonce = UInt8(String(code.suffix(2)), radix: 16) else {
            throw DriverError.pairingFailed("Код legacy-сопряжения должен содержать 4 шестнадцатеричных символа")
        }
        var input = Data(clientModulus)
        input.append(contentsOf: [0x01, 0x00, 0x01])
        input.append(contentsOf: serverModulus)
        input.append(contentsOf: [0x01, 0x00, 0x01])
        input.append(nonce)
        return [UInt8](SHA256.hash(data: input))
    }

    static let commandConfiguration = Data([
        1, 0, 0, 21,
        0, 0, 0, 1, 0, 0, 0, 1, 32, 3, 0, 0, 0, 0, 0, 0, 4, 116, 101, 115, 116
    ])

    static func key(code: Int32, down: Bool) -> Data {
        let action: [UInt8] = down
            ? [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(truncatingIfNeeded: code)]
            : [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, UInt8(truncatingIfNeeded: code)]
        return Data([1, 2, 0, 16] + action)
    }
}

final class LegacyV1JSONMessageStream: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private let maximumLength: UInt32 = 1_000_000

    func append(_ data: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(contentsOf: data)
        var messages: [Data] = []

        while buffer.count >= 4 {
            let length = (UInt32(buffer[0]) << 24)
                | (UInt32(buffer[1]) << 16)
                | (UInt32(buffer[2]) << 8)
                | UInt32(buffer[3])
            guard length > 0, length <= maximumLength else {
                buffer.removeAll(keepingCapacity: true)
                return messages
            }
            let total = 4 + Int(length)
            guard buffer.count >= total else { break }
            messages.append(Data(buffer[4..<total]))
            buffer.removeFirst(total)
        }
        return messages
    }
}

final class LegacyV1CommandMessageStream: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private let maximumLength = 65_535

    func append(_ data: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(contentsOf: data)
        var messages: [Data] = []

        while buffer.count >= 4 {
            guard buffer[0] == 1 else {
                buffer.removeAll(keepingCapacity: true)
                return messages
            }
            let length = (Int(buffer[2]) << 8) | Int(buffer[3])
            guard length <= maximumLength else {
                buffer.removeAll(keepingCapacity: true)
                return messages
            }
            let total = 4 + length
            guard buffer.count >= total else { break }
            messages.append(Data(buffer[0..<total]))
            buffer.removeFirst(total)
        }
        return messages
    }
}

private final class LegacyV1FrameReader: @unchecked Sendable {
    private var iterator: AsyncThrowingStream<Data, Error>.Iterator
    private let readLock = NSLock()
    private var readInProgress = false

    init(_ stream: AsyncThrowingStream<Data, Error>) {
        iterator = stream.makeAsyncIterator()
    }

    func next(timeout: Double, timeoutMessage: String) async throws -> Data {
        try beginRead()
        defer { endRead() }

        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { [weak self] in
                guard let self else {
                    throw DriverError.connectionFailed(timeoutMessage)
                }
                return try await self.readNext()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw DriverError.connectionFailed(timeoutMessage)
            }
            defer { group.cancelAll() }
            guard let frame = try await group.next() else {
                throw DriverError.connectionFailed(timeoutMessage)
            }
            return frame
        }
    }

    private func beginRead() throws {
        readLock.lock()
        defer { readLock.unlock() }
        guard !readInProgress else {
            throw DriverError.connectionFailed("Параллельное чтение legacy-потока не поддерживается")
        }
        readInProgress = true
    }

    private func endRead() {
        readLock.lock()
        readInProgress = false
        readLock.unlock()
    }

    private func readNext() async throws -> Data {
        guard let frame = try await iterator.next() else {
            throw DriverError.connectionFailed("Поток Android TV Remote v1 закрыт")
        }
        return frame
    }
}
