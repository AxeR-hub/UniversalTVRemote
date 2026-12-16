import Foundation

final class AndroidTVRemote2Driver: TVDeviceDriver, PairingDriver, @unchecked Sendable {
    let device: TVDevice
    private var storedCredentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var socket: TLSSocketConnection?
    private var readerTask: Task<Void, Never>?
    private var connected = false
    private var negotiatedFeatures: Int32 = 0
    private var usesTCLSettingsKey = false
    private var imeState = AndroidTVIMEState()
    private var fieldText: String?
    private var imeSelectionStart: Int32 = 0
    private var imeSelectionEnd: Int32 = 0
    private let imeStateLock = NSLock()
    private let clientName: String

    private let stateLock = NSLock()
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    private(set) var state: ConnectionState = .idle
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        imeStateLock.lock()
        let features = negotiatedFeatures
        imeStateLock.unlock()
        var result: Set<DriverCapability> = [.dpad, .channels, .playback]
        if features & 4 != 0 { result.formUnion([.textInput, .voiceText, .search]) }
        if features & 32 != 0 { result.insert(.power) }
        if features & 512 != 0 { result.insert(.apps) }
        return result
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
        guard let clientCertificateData = KeychainStore.getData(account: "cert.\(certificateID)"),
              let clientCertificate = SecCertificateCreateWithData(nil, clientCertificateData as CFData) else {
            throw DriverError.pairingFailed("Не удалось загрузить клиентский сертификат")
        }
        await MainActor.run { [sink = credentialsSink, credentials = storedCredentials] in
            sink?(credentials)
        }
        emit(.connecting)
        let pinning = TLSPinning(allowsPairing: true)
        let socket = TLSSocketConnection(host: device.host, port: 6467, identity: identity, pinning: pinning)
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
            try pinning.confirmPairing()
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
        // Tear down any stale TLS session before negotiating a fresh Remote v2 session.
        await disconnect()
        guard TLSPinning.hasRecord(host: device.host, port: 6467) ||
              TLSPinning.hasRecord(host: device.host, port: 6466) else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Выполните сопряжение, чтобы подтвердить сертификат ТВ")
        }
        guard let certID = storedCredentials.certificateID,
              KeychainStore.loadPrivateKey(tag: "key.\(certID)") != nil,
              let certData = KeychainStore.getData(account: "cert.\(certID)"),
              let certificate = SecCertificateCreateWithData(nil, certData as CFData),
              let identity = try? SelfSignedCertificate.identity(certificate: certificate, privateKeyTag: "key.\(certID)") else {
            emit(.pairingRequired)
            throw DriverError.pairingFailed("Нет сохранённого сертификата — выполните сопряжение")
        }

        imeStateLock.lock()
        negotiatedFeatures = 0
        imeState = AndroidTVIMEState()
        fieldText = nil
        imeSelectionStart = 0
        imeSelectionEnd = 0
        imeStateLock.unlock()

        emit(.connecting)
        tvLog("Remote v2 connect: host=\(device.host), port=6466", subsystem: "androidtv2")
        let socket = TLSSocketConnection(host: device.host, port: 6466, identity: identity,
                                         pinning: TLSPinning(previouslyPairedPort: 6467))
        self.socket = socket
        let frames = ProtobufMessageStream()
        // Keep a permanent observer before the handshake waiters are installed.
        // IME focus/counter notifications can arrive as soon as IME is enabled,
        // including before RemoteStart; waitForRemoteMessage forwards to this
        // observer so those notifications are never discarded.
        frames.onMessage = { [weak self] bytes in
            self?.handleRemoteMessage(bytes)
        }
        socket.start()
        startReader(socket: socket, frames: frames)

        do {
            let configure = try await waitForRemoteMessage(
                frames, field: AndroidTVRemoteField.remoteConfigure, timeout: 10)
            let supported = configure.featureMask ?? 0
            tvLog("RemoteConfigure received: featureMask=\(supported)", subsystem: "androidtv2")
            let requested: Int32 = 1 | 2 | 4 | 32 | 512 // ping, keys, IME, power, app links
            let activeFeatures = requested & supported
            tvLog("Negotiated remote features: requested=\(requested), active=\(activeFeatures)", subsystem: "androidtv2")
            guard activeFeatures & 2 != 0 else {
                throw DriverError.unsupported("Android TV не объявил поддержку команд пульта")
            }
            imeStateLock.lock()
            negotiatedFeatures = activeFeatures
            let identity = [configure.deviceModel, configure.deviceVendor, device.brand, device.model]
                .compactMap { $0 }.joined(separator: " ").lowercased()
            usesTCLSettingsKey = ["uniontv", "thomson", "tcl", "v8-r41kt01"].contains { identity.contains($0) }
            imeStateLock.unlock()
            if activeFeatures & 4 == 0 {
                tvLog("IME unavailable; continuing with remote key support", subsystem: "androidtv2")
            }

            try await socket.send(AndroidTVMessages.framed(
                AndroidTVMessages.remoteConfigureResponse(features: activeFeatures)))
            tvLog("RemoteConfigure response sent", subsystem: "androidtv2")

            _ = try await waitForRemoteMessage(
                frames, field: AndroidTVRemoteField.remoteSetActive, timeout: 10)
            tvLog("RemoteSetActive received", subsystem: "androidtv2")
            try await socket.send(AndroidTVMessages.framed(
                AndroidTVMessages.remoteSetActiveResponse(features: activeFeatures)))
            tvLog("RemoteSetActive response sent", subsystem: "androidtv2")

            let startMessage = try await waitForRemoteMessage(
                frames, field: AndroidTVRemoteField.remoteStart, timeout: 10)
            tvLog("RemoteStart received: started=\(String(describing: startMessage.started))", subsystem: "androidtv2")

            connected = true
            emit(.connected)
            tvLog("Remote v2 session is active", subsystem: "androidtv2")

        } catch {
            tvLog("Remote v2 handshake failed: \(error.localizedDescription)", subsystem: "androidtv2")
            connected = false
            socket.close()
            readerTask?.cancel()
            self.socket = nil
            emit(.disconnected)
            throw error
        }
    }

    private func handleRemoteMessage(_ bytes: [UInt8]) {
        guard let message = AndroidTVMessages.parseRemote(bytes) else { return }
        imeStateLock.lock()
        imeState.update(from: message)
        if message.payloadField == AndroidTVRemoteField.remoteImeKeyInject ||
            message.payloadField == AndroidTVRemoteField.remoteImeShowRequest {
            fieldText = message.hasIMEField ? message.fieldText ?? "" : nil
        }
        if let start = message.selectionStart { imeSelectionStart = start }
        if let end = message.selectionEnd { imeSelectionEnd = end }
        let currentFieldCounter = imeState.fieldCounter
        let currentCounter = imeState.counter
        let currentSelectionStart = imeSelectionStart
        let currentSelectionEnd = imeSelectionEnd
        imeStateLock.unlock()

        if message.payloadField == AndroidTVRemoteField.remoteImeKeyInject ||
           message.payloadField == AndroidTVRemoteField.remoteImeShowRequest {
            tvLog(
                "IME focus: field=\(currentFieldCounter), textCounter=\(currentCounter), selection=\(currentSelectionStart)...\(currentSelectionEnd)",
                subsystem: "androidtv2"
            )
        }
        if message.payloadField == AndroidTVRemoteField.remotePingRequest,
           let value = message.pingValue {
            Task {
                try? await sendRaw(AndroidTVMessages.remotePingResponse(value: value))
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
                    tvLog("Socket error (connected=\(self.connected)): \(message)", subsystem: "androidtv2")
                    if self.connected {
                        self.connected = false
                        self.emit(.failed(message))
                    }
                    return
                case .closed:
                    tvLog("Socket closed (connected=\(self.connected))", subsystem: "androidtv2")
                    if self.connected {
                        self.connected = false
                        self.emit(.disconnected)
                    }
                    return
                }
            }
        }
    }

    func disconnect() async {
        connected = false
        readerTask?.cancel()
        socket?.close()
        socket = nil
        emit(.disconnected)
    }

    func press(_ key: RemoteKey) async throws {
        let code = AndroidTVKeyCode.code(for: key)
        if key == .source {
            try await sendFramed(AndroidTVMessages.framedKeyPress(keyCode: code))
        } else {
            try await sendRaw(AndroidTVMessages.remoteKeyInject(keyCode: code))
        }
    }

    func release(_ key: RemoteKey) async throws {
        // Remote v2 uses a single SHORT key-injection message for ordinary taps.
    }

    func sendText(_ text: String) async throws {
        guard !text.isEmpty else { return }
        guard capabilities.contains(.textInput) else {
            throw DriverError.unsupported("Телевизор не поддерживает клавиатурный ввод IME")
        }
        imeStateLock.lock()
        let input = imeState
        let selectionStart = imeSelectionStart
        let selectionEnd = imeSelectionEnd
        imeStateLock.unlock()
        guard input.hasField else {
            throw DriverError.unsupported("откройте поле ввода на телевизоре пультом и повторите отправку")
        }
        let fieldCounter = input.fieldCounter
        let textCounter = input.counter
        tvLog(
            "Sending IME text: utf16Length=\(text.utf16.count), field=\(fieldCounter), textCounter=\(textCounter), tvSelection=\(selectionStart)...\(selectionEnd)",
            subsystem: "androidtv2"
        )
        try await sendRaw(AndroidTVMessages.remoteImeBatchEdit(
            text,
            imeCounter: textCounter,
            fieldCounter: fieldCounter
        ))
        // The TV owns the text counter and selection state. They are refreshed
        // from its IME status notifications; do not guess/increment them locally.
    }

    struct TextFieldSnapshot: Equatable {
        let field: Int32
        let text: String
    }

    var activeTextField: TextFieldSnapshot? {
        imeStateLock.lock()
        defer { imeStateLock.unlock() }
        guard imeState.hasField, let fieldText else { return nil }
        return TextFieldSnapshot(field: imeState.fieldCounter, text: fieldText)
    }

    func updateTextField(_ field: Int32, from previous: String, to text: String) async throws {
        guard activeTextField?.field == field else {
            throw DriverError.unsupported("активное поле на телевизоре изменилось")
        }
        let common = zip(previous, text).prefix { $0.0 == $0.1 }.count
        if common < previous.count {
            try await sendRaw(AndroidTVMessages.remoteKeyInject(keyCode: AndroidTVKeyCode.moveEnd))
        }
        for _ in previous.dropFirst(common) {
            try Task.checkCancellation()
            guard activeTextField?.field == field else { return }
            try await sendRaw(AndroidTVMessages.remoteKeyInject(keyCode: AndroidTVKeyCode.delete))
        }
        try Task.checkCancellation()
        guard activeTextField?.field == field else { return }
        try await sendText(String(text.dropFirst(common)))
    }

    func pressEnter() async throws {
        try await sendRaw(AndroidTVMessages.remoteKeyInject(keyCode: AndroidTVKeyCode.enter))
    }

    func search(_ query: String) async throws {
        try await press(.search)
        try await Task.sleep(nanoseconds: 900_000_000)
        try await sendText(query)
        try await Task.sleep(nanoseconds: 500_000_000)
        try await pressEnter()
    }

    func launchApp(_ shortcut: AppShortcut) async throws {
        if shortcut.id == "settings" {
            try await openSettings()
            return
        }
        guard let appLink = Self.appLink(for: shortcut) else {
            throw DriverError.unsupported("для приложения «\(shortcut.name)» не настроена проверенная Android TV ссылка")
        }
        try await sendRaw(AndroidTVMessages.remoteAppLinkLaunchRequest(appLink: appLink))
    }

    // Android TV Remote v2 APP_LINK_LAUNCH_REQUEST accepts a URI, not an
    // Android package name. Package IDs sent as the URI are rejected by many
    // current Remote Services builds and can terminate the active session.
    // Prefer the apps' documented deep links / verified web app links.
    static func appLink(for shortcut: AppShortcut) -> String? {
        switch shortcut.id {
        case "youtube": return "https://www.youtube.com"
        case "netflix": return "https://www.netflix.com/title"
        case "prime": return "https://app.primevideo.com"
        case "spotify": return "spotify://"
        case "browser": return "https://www.google.com"
        default: return nil
        }
    }

    func powerToggle() async throws {
        try await press(.power)
    }

    func openSettings() async throws {
        imeStateLock.lock()
        let isTCL = usesTCLSettingsKey
        imeStateLock.unlock()
        if isTCL {
            try await openTCLSettings()
        } else {
            try await openQuickSettings()
        }
    }

    func openTCLSettings() async throws {
        tvLog("Opening Thomson/TCL settings with the remote gear key (4077)", subsystem: "androidtv2")
        try await sendFramed(AndroidTVMessages.framedKeyPress(keyCode: AndroidTVKeyCode.tclSettings))
    }

    func openQuickSettings() async throws {
        try await sendRaw(AndroidTVMessages.remoteKeyInject(keyCode: AndroidTVKeyCode.settings))
    }

    private func sendRaw(_ data: Data) async throws {
        try await sendFramed(AndroidTVMessages.framed(data))
    }

    private func sendFramed(_ data: Data) async throws {
        guard connected, let socket else {
            tvLog("Command rejected: connected=\(connected), socketPresent=\(self.socket != nil)", subsystem: "androidtv2")
            throw DriverError.connectionFailed("Нет соединения")
        }
        do {
            try await socket.send(data)
        } catch {
            tvLog("Command send failed: \(error.localizedDescription)", subsystem: "androidtv2")
            connected = false
            emit(.failed(error.localizedDescription))
            throw error
        }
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

private func waitForRemoteMessage(_ frames: ProtobufMessageStream,
                                 field: Int,
                                 timeout: Double) async throws -> AndroidTVMessages.RemoteMessage {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<AndroidTVMessages.RemoteMessage, Error>) in
        let previous = frames.onMessage
        let lock = NSLock()
        var resumed = false
        func finish(_ result: Result<AndroidTVMessages.RemoteMessage, Error>) {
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
            finish(.failure(DriverError.connectionFailed("Тайм-аут ожидания ответа Android TV")))
        }
        frames.onMessage = { message in
            previous?(message)
            guard let parsed = AndroidTVMessages.parseRemote(message) else { return }
            if parsed.payloadField == AndroidTVRemoteField.remoteError {
                timeoutTask.cancel()
                finish(.failure(DriverError.badResponse("Android TV вернул ошибку")))
            } else if parsed.payloadField == field {
                timeoutTask.cancel()
                finish(.success(parsed))
            }
        }
    }
}
