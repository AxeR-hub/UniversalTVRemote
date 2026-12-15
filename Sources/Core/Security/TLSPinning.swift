import Foundation
import Security
import CryptoKit

enum TLSPinning {
    /// Accepts normal system-trusted certificates. For private/self-signed TV
    /// certificates, trust is established on first use and pinned by host:port.
    /// Subsequent connections must present the same leaf certificate fingerprint.
    static func verify(serverTrust: SecTrust, host: String, port: Int) -> Bool {
        let account = "tls.pin.\(host.lowercased()).\(port)"

        if let certificate = (SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate])?.first {
            let certificateData = SecCertificateCopyData(certificate) as Data
            let fingerprint = SHA256.hash(data: certificateData)
                .map { String(format: "%02x", $0) }.joined()

            if let pinned = KeychainStore.getString(account: account) {
                return constantTimeEqual(pinned, fingerprint)
            }

            var trustError: CFError?
            if SecTrustEvaluateWithError(serverTrust, &trustError) {
                return true
            }

            do {
                try KeychainStore.setString(fingerprint, account: account)
                tvLog("Pinned first-use TLS certificate for \(host):\(port)", subsystem: "tls")
                return true
            } catch {
                tvLog("Unable to persist TLS certificate pin: \(error.localizedDescription)", subsystem: "tls")
                return false
            }
        }

        var trustError: CFError?
        return SecTrustEvaluateWithError(serverTrust, &trustError)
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
