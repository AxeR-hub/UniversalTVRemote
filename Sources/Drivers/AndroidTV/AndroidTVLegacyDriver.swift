import CryptoKit
import Foundation
import Security

final class AndroidTVLegacyDriver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var socket: TLSSocketConnection?
    private var readerTask: Task<Void, Never>?
    private var connected = false
    private let clientName: String

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        [.dpad, .textInput, .power, .playback]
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
           let key = KeychainStore.loadPrivateKey(tag: "key.\(certID)"),
           let certData = KeychainStore.getData(account: "cert.\(certID)"),
           let certificate = SecCertificateCreateWithData(nil, certData as CFData),
           let identity = SelfSignedCertificate.identity(certificate: certificate) {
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
        let (identity, _) = try currentIdentity()
        await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
            sink?(credentials)
        }
        emit(.connecting)
        let socket = TLSSocketConnection(host: device.host, port: 6466, identity: identity)
        socket.start()
        let pairingTimeout = Task {
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            } catch {
                return
            }
            socket.close()
        }
        defer { pairingTimeout.cancel() }

        let messageStream = AnymoteMessageStream()
        let received = AsyncStream<AnymoteMessage> { continuation in
            let task = Task {
                for await event in socket.events {
                    switch event {
                    case .data(let data):
                        for message in messageStream.append(data) {
                            continuation.yield(message)
                        }
                    case .closed, .error:
                        continuation.finish()
                        return
                    case .connected:
                        break
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }

        do {
            try await socket.send(AnymoteCodec.encode(type: .deviceInfo,
                payload: AnymoteCodec.protobufDeviceInfo(name: clientName)))

            var pinAccepted = false
            for await message in received {
                switch message.type {
                case .pairingString:
                    let pairingString = String(data: Data(message.payload), encoding: .utf8) ?? ""
                    let pin = try await pinProvider()
                    let secret = Data(AnymoteCodec.sha256(Data((pin + pairingString).utf8))).base64EncodedString()
                    try await socket.send(AnymoteCodec.encode(type: .pairingResponse,
                        payload: Data(secret.utf8)))
                    try await socket.send(AnymoteCodec.encode(type: .pairingOption,
                        payload: AnymoteCodec.protobufEncoding()))
                case .pairingAcceptance:
                    let accepted = !message.payload.isEmpty &&
                        String(data: Data(message.payload), encoding: .utf8)?.lowercased() != "error"
                    if accepted {
                        pinAccepted = true
                    } else {
                        throw DriverError.pairingFailed("ТВ отклонило сопряжение")
                    }
                default:
                    continue
                }
                if pinAccepted { break }
            }
            guard pinAccepted else {
                throw DriverError.pairingFailed("Сопряжение не подтверждено")
            }
        } catch {
            socket.close()
            emit(.disconnected)
            throw error
        }
        socket.close()

        emit(.pairingRequired)
    }

    func connect() async throws {
        guard let certID = storedCredentials.certificateID,
              let key = KeychainStore.loadPrivateKey(tag: "key.\(certID)"),
              let certData = KeychainStore.getData(account: "cert.\(certID)"),
              let certificate = SecCertificateCreateWithData(nil, certData as CFData),
              let identity = SelfSignedCertificate.identity(certificate: certificate) else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Нет сохранённого сертификата — выполните сопряжение")
        }

        emit(.connecting)
        let socket = TLSSocketConnection(host: device.host, port: 6467, identity: identity)
        self.socket = socket
        socket.start()
        try await withTimeout(seconds: 8, message: "ТВ не открыло legacy-канал пульта") {
            for await event in socket.events {
                if case .connected = event { return }
                if case .error(let message) = event {
                    throw DriverError.connectionFailed(message)
                }
            }
            throw DriverError.connectionFailed("Соединение закрыто")
        }
        connected = true
        emit(.connected)
        readerTask?.cancel()
        readerTask = Task { [weak self] in
            for await event in socket.events {
                guard let self else { return }
                switch event {
                case .error(let message):
                    if self.connected {
                        self.connected = false
                        self.emit(.failed(message))
                    }
                    return
                case .closed:
                    if self.connected {
                        self.connected = false
                        self.emit(.disconnected)
                    }
                    return
                case .connected, .data:
                    continue
                }
            }
        }
        try await socket.send(AnymoteCodec.encode(
            type: .deviceInfo,
            payload: AnymoteCodec.protobufDeviceInfo(name: clientName)))
    }

    func disconnect() async {
        connected = false
        readerTask?.cancel()
        socket?.close()
        socket = nil
        emit(.disconnected)
    }

    func press(_ key: RemoteKey) async throws {
        try await sendKey(AndroidTVKeyCode.code(for: key), down: true)
    }

    func release(_ key: RemoteKey) async throws {
        try await sendKey(AndroidTVKeyCode.code(for: key), down: false)
    }

    private func sendKey(_ code: Int32, down: Bool) async throws {
        guard connected, let socket else { throw DriverError.connectionFailed("Нет соединения") }
        let action: Int32 = down ? 0 : 1
        try await socket.send(AnymoteCodec.encode(type: .anymoteKey,
            payload: AnymoteCodec.protobufKey(keyCode: code, action: action)))
    }

    func sendText(_ text: String) async throws {
        guard connected, let socket else { throw DriverError.connectionFailed("Нет соединения") }
        try await socket.send(AnymoteCodec.encode(type: .anymoteString,
            payload: Data(text.utf8)))
    }

    func powerToggle() async throws {
        try await press(.power)
    }

    func launchApp(_ shortcut: AppShortcut) async throws {
        throw DriverError.unsupported("запуск приложений")
    }
}

struct AnymoteMessage {
    enum MessageType: UInt8 {
        case pairingString = 1
        case pairingResponse = 2
        case pairingOption = 3
        case pairingAcceptance = 4
        case deviceInfo = 5
        case anymoteKey = 6
        case anymoteData = 7
        case anymoteString = 8
        case anymotePing = 9
        case anymotePingResponse = 10
        case anymoteCancel = 11
    }

    var type: MessageType
    var payload: [UInt8]
}

enum AnymoteCodec {
    static func encode(type: AnymoteMessage.MessageType, payload: Data) -> Data {
        var out: [UInt8] = [type.rawValue]
        let length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: length) { out.append(contentsOf: $0) }
        out.append(contentsOf: [UInt8](payload))
        return Data(out)
    }

    static func decodeAll(_ data: Data) -> [AnymoteMessage] {
        var messages: [AnymoteMessage] = []
        let bytes = [UInt8](data)
        var offset = 0
        while offset + 5 <= bytes.count {
            guard let type = AnymoteMessage.MessageType(rawValue: bytes[offset]) else { break }
            let length = (UInt32(bytes[offset + 1]) << 24)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 8)
                | UInt32(bytes[offset + 4])
            offset += 5
            guard offset + Int(length) <= bytes.count else { break }
            messages.append(AnymoteMessage(type: type, payload: Array(bytes[offset..<(offset + Int(length))])))
            offset += Int(length)
        }
        return messages
    }

    static func protobufKey(keyCode: Int32, action: Int32) -> Data {
        Data(Protobuf.int32(field: 1, keyCode) + Protobuf.int32(field: 2, action))
    }

    static func protobufDeviceInfo(name: String) -> Data {
        Data(Protobuf.string(field: 1, name) + Protobuf.int32(field: 2, 2))
    }

    static func protobufEncoding() -> Data {
        Data(Protobuf.message(field: 1, Protobuf.int32(field: 1, 1)))
    }

    static func sha256(_ data: Data) -> [UInt8] {
        [UInt8](SHA256.hash(data: data))
    }
}


/// Incremental decoder for the legacy Anymote TCP stream. TCP may split a
/// header/payload across reads or combine several messages into one read.
final class AnymoteMessageStream {
    private static let maximumPayloadLength: UInt32 = 1_000_000
    private var buffer: [UInt8] = []

    func append(_ data: Data) -> [AnymoteMessage] {
        buffer.append(contentsOf: data)
        var messages: [AnymoteMessage] = []
        var offset = 0

        while buffer.count - offset >= 5 {
            guard let type = AnymoteMessage.MessageType(rawValue: buffer[offset]) else {
                buffer.removeAll(keepingCapacity: true)
                return messages
            }

            let length = (UInt32(buffer[offset + 1]) << 24)
                | (UInt32(buffer[offset + 2]) << 16)
                | (UInt32(buffer[offset + 3]) << 8)
                | UInt32(buffer[offset + 4])
            guard length <= Self.maximumPayloadLength else {
                buffer.removeAll(keepingCapacity: true)
                return messages
            }

            let totalLength = 5 + Int(length)
            guard buffer.count - offset >= totalLength else { break }

            let payloadStart = offset + 5
            let payloadEnd = payloadStart + Int(length)
            messages.append(AnymoteMessage(
                type: type,
                payload: Array(buffer[payloadStart..<payloadEnd])
            ))
            offset += totalLength
        }

        if offset > 0 {
            buffer.removeFirst(offset)
        }
        if buffer.count > Int(Self.maximumPayloadLength) + 5 {
            buffer.removeAll(keepingCapacity: true)
        }
        return messages
    }

    func reset() {
        buffer.removeAll(keepingCapacity: true)
    }
}
