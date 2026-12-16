import Foundation

final class WebSocketChannel: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    enum Event {
        case connected
        case text(String)
        case binary(Data)
        case closed
        case error(String)
    }

    let events: AsyncStream<Event>
    private var continuation: AsyncStream<Event>.Continuation?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private let pinning: TLSPinning
    private let mismatchLock = NSLock()
    private var certificateMismatchDetected = false

    private func markCertificateMismatch() {
        mismatchLock.lock()
        certificateMismatchDetected = true
        mismatchLock.unlock()
    }

    private var hasCertificateMismatch: Bool {
        mismatchLock.lock()
        defer { mismatchLock.unlock() }
        return certificateMismatchDetected
    }

    private init(pinning: TLSPinning) {
        self.pinning = pinning
        var continuation: AsyncStream<Event>.Continuation?
        events = AsyncStream { continuation = $0 }
        self.continuation = continuation
        super.init()
    }

    static func connect(url: URL, pinning: TLSPinning = TLSPinning()) async throws -> WebSocketChannel {
        let channel = WebSocketChannel(pinning: pinning)
        do {
            try await channel.open(url: url)
            return channel
        } catch {
            // A failed/expired handshake must not leave its URLSession task
            // alive while a driver tries the next protocol endpoint.
            channel.close()
            throw error
        }
    }

    private func open(url: URL) async throws {
        guard url.scheme?.lowercased() == "wss", url.host != nil,
              url.user == nil, url.password == nil else {
            throw DriverError.connectionFailed("Требуется защищённый WebSocket")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()
        try await withTimeout(seconds: 10, message: "WebSocket connect timeout") {
            for await event in self.events {
                if case .connected = event { return }
                if case .error(let message) = event {
                    throw DriverError.connectionFailed(message)
                }
            }
            throw DriverError.connectionFailed("WebSocket closed before opening")
        }
        receiveLoop()
    }

    func send(text: String) async throws {
        guard let task else { throw DriverError.connectionFailed("WebSocket закрыт") }
        try await task.send(.string(text))
    }

    func send(binary data: Data) async throws {
        guard let task else { throw DriverError.connectionFailed("WebSocket закрыт") }
        try await task.send(.data(data))
    }

    func close() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.continuation?.yield(.text(text))
                case .data(let data):
                    self.continuation?.yield(.binary(data))
                @unknown default:
                    break
                }
                self.receiveLoop()
            case .failure(let error):
                self.continuation?.yield(.error(error.localizedDescription))
                self.continuation?.yield(.closed)
                self.continuation?.finish()
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        continuation?.yield(.connected)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        continuation?.yield(.closed)
        continuation?.finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            let host = challenge.protectionSpace.host
            let port = challenge.protectionSpace.port
            guard pinning.verify(
                serverTrust: trust,
                host: host,
                port: port,
                onCertificateMismatch: { [weak self] in self?.markCertificateMismatch() }) else {
                let message = hasCertificateMismatch
                    ? "Сертификат телевизора изменился. Сбросьте сохранённое доверие и выполните повторное подключение."
                    : "Не удалось проверить TLS-сертификат телевизора."
                continuation?.yield(.error(message))
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}


