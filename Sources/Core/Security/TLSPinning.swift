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

        if let pinned = KeychainStore.getString(account: account) {
            if pinned == systemTrustedMarker {
                // The first connection had a publicly/system-trusted chain.
                // Do not later accept a self-signed certificate as a fallback.
                var trustError: CFError?
                let trusted = SecTrustEvaluateWithError(serverTrust, &trustError)
                if !trusted { onCertificateMismatch?() }
                return trusted
            }
            let matches = constantTimeEqual(pinned, fingerprint)
            if !matches { onCertificateMismatch?() }
            return matches
        }

        var trustError: CFError?
        if SecTrustEvaluateWithError(serverTrust, &trustError) {
            do {
                try KeychainStore.setString(systemTrustedMarker, account: account)
                return true
            } catch {
                tvLog("Unable to persist TLS trust mode: \(error.localizedDescription)", subsystem: "tls")
                return false
            }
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
