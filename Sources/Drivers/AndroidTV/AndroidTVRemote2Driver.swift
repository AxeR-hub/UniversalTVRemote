import Foundation

final class AndroidTVRemote2Driver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var socket: TLSSocketConnection?
    private var readerTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var connected = false
    private let clientName: String

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        [.dpad, .textInput, .voiceText, .power, .channels, .playback, .apps, .search]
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
        let (identity, certificateID) = try currentIdentity()
        guard let clientCertificateData = KeychainStore.getData(account: "cert.\(certificateID)"),
              let clientCertificate = SecCertificateCreateWithData(nil, clientCertificateData as CFData) else {
            throw DriverError.pairingFailed("Не удалось загрузить клиентский сертификат")
        }
        await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
            sink?(credentials)
        }
        emit(.connecting)
        let socket = TLSSocketConnection(host: device.host, port: 6467, identity: identity)
        let frames = ProtobufMessageStream()
        socket.start()
        startReader(socket: socket, frames: frames)

        do {
            try await socket.send(AndroidTVMessages.framed(AndroidTVMessages.pairingRequest(
                serviceName: "atvremote", clientName: clientName)))
            let requestAck = try await waitForPairingAck(frames, field: AndroidTVPairingField.pairingRequestAck)
            let serverName = requestAck.serverName ?? device.host

            try await socket.send(AndroidTVMessages.framed(AndroidTVMessages.pairingOption()))
            _ = try await waitForPairingAck(frames, field: AndroidTVPairingField.options)

            try await socket.send(AndroidTVMessages.framed(AndroidTVMessages.pairingConfiguration()))
            _ = try await waitForPairingAck(frames, field: AndroidTVPairingField.configurationAck)

            guard let serverCertificate = socket.peerCertificate else {
                throw DriverError.pairingFailed("Телевизор не предоставил TLS-сертификат")
            }

            var secret: [UInt8]?
            for _ in 0..<3 {
                let pin = try await pinProvider()
                do {
                    secret = try AndroidTVMessages.pairingSecret(
                        clientCertificate: clientCertificate,
                        serverCertificate: serverCertificate,
                        pin: pin)
                    break
                } catch DriverError.pairingFailed(_) {
                    continue
                }
            }
            guard let secret else {
                throw DriverError.pairingFailed("Не удалось проверить код. Запустите сопряжение заново.")
            }

            try await socket.send(AndroidTVMessages.framed(AndroidTVMessages.pairingSecret(secret)))
            let secretAck = try await waitForPairingAck(frames, field: AndroidTVPairingField.secretAck)
            guard secretAck.status == AndroidTVPairingStatus.ok else {
                throw DriverError.pairingFailed("Телевизор отклонил код (статус \(secretAck.status))")
            }
            tvLog("Pairing finished with \(serverName)", subsystem: device.kind.rawValue)
        } catch {
            socket.close()
            readerTask?.cancel()
            emit(.disconnected)
            throw error
        }

        socket.close()
        readerTask?.cancel()
        emit(.idle)
    }

    func connect() async throws {
        guard let certID = storedCredentials.certificateID,
              KeychainStore.loadPrivateKey(tag: "key.\(certID)") != nil,
              let certData = KeychainStore.getData(account: "cert.\(certID)"),
              let certificate = SecCertificateCreateWithData(nil, certData as CFData),
              let identity = SelfSignedCertificate.identity(certificate: certificate) else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Нет сохранённого сертификата — выполните сопряжение")
        }

        emit(.connecting)
        let socket = TLSSocketConnection(host: device.host, port: 6466, identity: identity)
        self.socket = socket
        let frames = ProtobufMessageStream()
        socket.start()
        startReader(socket: socket, frames: frames)

        do {
            try await socket.send(AndroidTVMessages.framed(AndroidTVMessages.remoteStart(deviceName: clientName)))
            try await waitForRemoteAck(frames, field: AndroidTVRemoteField.remoteStartAck, timeout: 8)
            connected = true
            emit(.connected)
            try await socket.send(AndroidTVMessages.framed(AndroidTVMessages.remoteSetActive()))
        } catch {
            connected = false
            socket.close()
            readerTask?.cancel()
            self.socket = nil
            emit(.disconnected)
            throw error
        }

        let weakSocket = socket
        keepAliveTask = Task { [weak self] in
            while let self, self.connected {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard self.connected else { return }
                try? await weakSocket.send(AndroidTVMessages.framed(AndroidTVMessages.remotePing()))
            }
        }
    }

    private func startReader(socket: TLSSocketConnection, frames: ProtobufMessageStream) {
        readerTask?.cancel()
        readerTask = Task { [weak self] in
            for await event in socket.events {
                guard let self else { return }
                switch event {
                case .connected:
                    tvLog("TLS ready", subsystem: "androidtv2")
                case .data(let data):
                    frames.append(data)
                case .error(let message):
                    tvLog("Socket error: \(message)", subsystem: "androidtv2")
                    if self.connected {
                        self.connected = false
                        self.keepAliveTask?.cancel()
                        self.emit(.failed(message))
                    }
                    return
                case .closed:
                    if self.connected {
                        self.connected = false
                        self.keepAliveTask?.cancel()
                        self.emit(.disconnected)
                    }
                    return
                }
            }
        }
    }

    func disconnect() async {
        connected = false
        keepAliveTask?.cancel()
        readerTask?.cancel()
        socket?.close()
        socket = nil
        emit(.disconnected)
    }

    func press(_ key: RemoteKey) async throws {
        try await sendRaw(AndroidTVMessages.remoteButtonPress(keyCode: AndroidTVKeyCode.code(for: key)))
    }

    func release(_ key: RemoteKey) async throws {
        try await sendRaw(AndroidTVMessages.remoteButtonRelease(keyCode: AndroidTVKeyCode.code(for: key)))
    }

    func sendText(_ text: String) async throws {
        try await sendRaw(AndroidTVMessages.remoteImeBuffer(text))
    }

    func pressEnter() async throws {
        try await sendRaw(AndroidTVMessages.remoteImeKeyCode(AndroidTVKeyCode.enter))
    }

    func search(_ query: String) async throws {
        try await press(.search)
        try await Task.sleep(nanoseconds: 900_000_000)
        try await sendText(query)
        try await Task.sleep(nanoseconds: 500_000_000)
        try await pressEnter()
    }

    func launchApp(_ shortcut: AppShortcut) async throws {
        try await sendRaw(AndroidTVMessages.remoteAppLinkLaunchRequest(packageName: shortcut.androidPackage))
    }

    func powerToggle() async throws {
        try await press(.power)
    }

    func streamVoice(samples: Data) async throws {
        try await sendRaw(AndroidTVMessages.remoteVoiceBegin(dataLength: Int32(samples.count)))
        let bytes = [UInt8](samples)
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 4096, bytes.count)
            try await sendRaw(AndroidTVMessages.remoteVoicePayload(Array(bytes[offset..<end])))
            offset = end
        }
        try await sendRaw(AndroidTVMessages.remoteVoiceEnd())
    }

    private func sendRaw(_ data: Data) async throws {
        guard connected, let socket else { throw DriverError.connectionFailed("Нет соединения") }
        try await socket.send(AndroidTVMessages.framed(data))
    }
}

private func waitForPairingAck(_ frames: ProtobufMessageStream,
                               field: Int) async throws -> AndroidTVMessages.PairingMessage {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<AndroidTVMessages.PairingMessage, Error>) in
        let previous = frames.onMessage
        let lock = NSLock()
        var resumed = false
        func finish(_ result: Result<AndroidTVMessages.PairingMessage, Error>) {
            lock.lock()
            let shouldResume = !resumed
            resumed = true
            lock.unlock()
            guard shouldResume else { return }
            frames.onMessage = previous
            cont.resume(with: result)
        }
        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: 15_000_000_000)
            } catch {
                return
            }
            finish(.failure(DriverError.pairingFailed("Таймаут ожидания ответа ТВ")))
        }
        frames.onMessage = { message in
            previous?(message)
            guard let parsed = AndroidTVMessages.parsePairing(message) else { return }
            if parsed.status != AndroidTVPairingStatus.ok {
                timeoutTask.cancel()
                finish(.failure(DriverError.pairingFailed("Статус сопряжения ТВ: \(parsed.status)")))
            } else if parsed.payloadField == field {
                timeoutTask.cancel()
                finish(.success(parsed))
            }
        }
    }
}

private func waitForRemoteAck(_ frames: ProtobufMessageStream,
                              field: Int,
                              timeout: Double) async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        let previous = frames.onMessage
        let lock = NSLock()
        var resumed = false
        func finish(_ result: Result<Void, Error>) {
            lock.lock()
            let shouldResume = !resumed
            resumed = true
            lock.unlock()
            guard shouldResume else { return }
            frames.onMessage = previous
            cont.resume(with: result)
        }
        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            } catch {
                return
            }
            finish(.failure(DriverError.connectionFailed("ТВ не подтвердило сеанс пульта")))
        }
        frames.onMessage = { message in
            previous?(message)
            guard let parsed = AndroidTVMessages.parseRemote(message) else { return }
            if parsed.payloadField == field {
                timeoutTask.cancel()
                finish(.success(()))
            } else if parsed.payloadField == AndroidTVRemoteField.remoteError {
                timeoutTask.cancel()
                finish(.failure(DriverError.badResponse("remote error \(parsed.errorCode ?? -1)")))
            }
        }
    }
}
