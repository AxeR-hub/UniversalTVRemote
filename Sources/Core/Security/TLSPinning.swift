import Foundation
import Security
import CryptoKit

/// The pending record lives only as long as this connection. A successful
/// application-level pairing must explicitly commit first-use trust.
final class TLSPinning: @unchecked Sendable {
    private static let systemTrustedMarker = "system-trusted"

    private let allowsPairing: Bool
    private let previouslyPairedPort: Int?
    private let lock = NSLock()
    private var pending: (account: String, record: String)?

    init(allowsPairing: Bool = false, previouslyPairedPort: Int? = nil) {
        self.allowsPairing = allowsPairing
        self.previouslyPairedPort = previouslyPairedPort
    }

    private static func account(host: String, port: Int) -> String {
        "tls.pin.\(host.lowercased()).\(port)"
    }

    static func hasRecord(host: String, port: Int) -> Bool {
        (try? KeychainStore.trustRecord(account: account(host: host, port: port))) != nil
    }

    func verify(serverTrust: SecTrust, host: String, port: Int,
                onCertificateMismatch: (() -> Void)? = nil) -> Bool {
        guard let certificate = (SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate])?.first else {
            return false
        }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
            .map { String(format: "%02x", $0) }.joined()
        let account = Self.account(host: host, port: port)

        do {
            if let pinned = try KeychainStore.trustRecord(account: account) {
                let matches = Self.matches(pinned, fingerprint: fingerprint, trust: serverTrust)
                if !matches { onCertificateMismatch?() }
                return matches
            }
            if let previouslyPairedPort,
               let paired = try KeychainStore.trustRecord(
                   account: Self.account(host: host, port: previouslyPairedPort)) {
                let matches = Self.matches(paired, fingerprint: fingerprint, trust: serverTrust)
                if !matches { onCertificateMismatch?() }
                return matches
            }
            let trusted = SecTrustEvaluateWithError(serverTrust, nil)
            guard allowsPairing else { return trusted }
            let record = trusted ? Self.systemTrustedMarker : fingerprint
            lock.lock()
            defer { lock.unlock() }
            // A second challenge cannot replace a pending decision in this session.
            if let pending { return pending.account == account && pending.record == record }
            pending = (account, record)
            return true
        } catch {
            tvLog("Unable to access TLS trust record: \(error.localizedDescription)", subsystem: "tls")
            return false
        }
    }

    func confirmPairing() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let pending else { return }
        try Self.commit(record: pending.record, account: pending.account)
        self.pending = nil
    }

    static func commit(record: String, account: String) throws {
        if try KeychainStore.insertTrustRecord(record, account: account) { return }
        guard try KeychainStore.trustRecord(account: account) == record else {
            throw DriverError.connectionFailed("TLS-сертификат изменился во время сопряжения")
        }
    }

    private static func matches(_ record: String, fingerprint: String, trust: SecTrust) -> Bool {
        if record == systemTrustedMarker { return SecTrustEvaluateWithError(trust, nil) }
        let left = Array(record.utf8)
        let right = Array(fingerprint.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }
}
