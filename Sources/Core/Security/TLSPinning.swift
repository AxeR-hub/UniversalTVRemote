import Foundation
import Security
import CryptoKit

enum TLSPinning {
    private static let systemTrustedMarker = "system-trusted"

    /// Accepts normal system-trusted certificates. For private/self-signed TV
    /// certificates, trust is established on first use and pinned by host:port.
    /// Subsequent connections must preserve the original trust mode.
    static func verify(serverTrust: SecTrust, host: String, port: Int,
                      onCertificateMismatch: (() -> Void)? = nil) -> Bool {
        let account = "tls.pin.\(host.lowercased()).\(port)"

        guard let certificate = (SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate])?.first else {
            // A server-trust challenge without a leaf certificate cannot be
            // pinned. Fail closed rather than bypassing an existing host pin.
            return false
        }

        let certificateData = SecCertificateCopyData(certificate) as Data
        let fingerprint = SHA256.hash(data: certificateData)
            .map { String(format: "%02x", $0) }.joined()

        do {
            // SecItemAdd is atomic. If another connection establishes trust
            // first, re-read and verify its record without overwriting it.
            for _ in 0..<2 {
                if let pinned = try KeychainStore.trustRecord(account: account) {
                    if pinned == systemTrustedMarker {
                        var trustError: CFError?
                        return SecTrustEvaluateWithError(serverTrust, &trustError)
                    }
                    let matches = constantTimeEqual(pinned, fingerprint)
                    if !matches { onCertificateMismatch?() }
                    return matches
                }

                var trustError: CFError?
                let trusted = SecTrustEvaluateWithError(serverTrust, &trustError)
                let record = trusted ? systemTrustedMarker : fingerprint
                if try KeychainStore.insertTrustRecord(record, account: account) {
                    return true
                }
            }
        } catch {
            tvLog("Unable to access TLS trust record: \(error.localizedDescription)", subsystem: "tls")
        }
        return false
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }
}
