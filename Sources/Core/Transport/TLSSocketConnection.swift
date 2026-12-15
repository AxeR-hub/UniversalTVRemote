import Foundation
import Network
import Security

final class TLSSocketConnection {
    enum Event {
        case connected
        case data(Data)
        case error(String)
        case closed
    }

    let events: AsyncStream<Event>
    private var continuation: AsyncStream<Event>.Continuation?
    private var connection: NWConnection?
    private let host: String
    private let port: UInt16
    private let identity: SecIdentity?
    private let acceptSelfSigned: Bool
    private let certificateLock = NSLock()
    private var peerCertificateStorage: SecCertificate?
    private var certificateMismatchDetected = false
    private let queue = DispatchQueue(label: "tvremote.tls.socket")

    init(host: String, port: Int, identity: SecIdentity? = nil, acceptSelfSigned: Bool = true) {
        self.host = host
        self.port = UInt16(clamping: port)
        self.identity = identity
        self.acceptSelfSigned = acceptSelfSigned
        var continuation: AsyncStream<Event>.Continuation?
        events = AsyncStream { continuation = $0 }
        self.continuation = continuation
    }

    var peerCertificate: SecCertificate? {
        certificateLock.lock()
        defer { certificateLock.unlock() }
        return peerCertificateStorage
    }

    private func storePeerCertificate(_ certificate: SecCertificate) {
        certificateLock.lock()
        peerCertificateStorage = certificate
        certificateLock.unlock()
    }

    private func markCertificateMismatch() {
        certificateLock.lock()
        certificateMismatchDetected = true
        certificateLock.unlock()
    }

    private var hasCertificateMismatch: Bool {
        certificateLock.lock()
        defer { certificateLock.unlock() }
        return certificateMismatchDetected
    }

    func start() {
        let parameters = NWParameters.tls
        if let tlsOptions = parameters.defaultProtocolStack.applicationProtocols.first as? NWProtocolTLS.Options {
            if let identity, let secIdentity = sec_identity_create(identity) {
                sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
            }
            if acceptSelfSigned {
                sec_protocol_options_set_verify_block(
                    tlsOptions.securityProtocolOptions,
                    { [weak self] _, trust, complete in
                        guard let self else {
                            complete(false)
                            return
                        }
                        let serverTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                        if let leaf = (SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate])?.first {
                            self.storePeerCertificate(leaf)
                        }
                        complete(TLSPinning.verify(
                            serverTrust: serverTrust,
                            host: self.host,
                            port: Int(self.port),
                            onCertificateMismatch: { [weak self] in self?.markCertificateMismatch() }
                        ))
                    },
                    queue)
            }
        }
        let endpoint = NWEndpoint.Host(host)
        guard let port = NWEndpoint.Port(rawValue: port) else {
            continuation?.yield(.error("Invalid port"))
            continuation?.finish()
            return
        }
        let connection = NWConnection(host: endpoint, port: port, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.continuation?.yield(.connected)
                self.receiveNext()
            case .failed(let error):
                let message = self.hasCertificateMismatch
                    ? "Сертификат телевизора изменился. Сбросьте сохранённое доверие и выполните повторное подключение."
                    : error.localizedDescription
                self.continuation?.yield(.error(message))
                self.continuation?.finish()
            case .cancelled:
                self.continuation?.yield(.closed)
                self.continuation?.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func send(_ data: Data) async throws {
        guard let connection else {
            throw DriverError.connectionFailed("Сокет закрыт")
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
    }

    func close() {
        connection?.cancel()
        connection = nil
    }

    private func receiveNext() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.continuation?.yield(.data(data))
            }
            if isComplete {
                self.continuation?.yield(.closed)
                self.continuation?.finish()
                return
            }
            if let error {
                self.continuation?.yield(.error(error.localizedDescription))
                self.continuation?.finish()
                return
            }
            self.receiveNext()
        }
    }
}
