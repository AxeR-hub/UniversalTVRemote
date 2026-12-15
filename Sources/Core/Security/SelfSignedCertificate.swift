import Foundation
import Security

enum CertificateError: Error {
    case keyGenerationFailed
    case signingFailed
    case identityCreationFailed
}

enum SelfSignedCertificate {
    static func createIdentity(commonName: String, keyTag: String) throws -> (identity: SecIdentity, certificateData: Data) {
        let privateKeyAttributes: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: Data(keyTag.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: privateKeyAttributes
        ]
        var keyError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &keyError) else {
            throw CertificateError.keyGenerationFailed
        }

        let certificateData: Data
        do {
            certificateData = try Self.certificateData(privateKey: privateKey, commonName: commonName)
        } catch {
            KeychainStore.deletePrivateKey(tag: keyTag)
            throw error
        }

        guard let certificate = SecCertificateCreateWithData(nil, certificateData as CFData) else {
            KeychainStore.deletePrivateKey(tag: keyTag)
            throw CertificateError.identityCreationFailed
        }
        guard let identity = identity(certificate: certificate) else {
            KeychainStore.removeCertificate(data: certificateData)
            KeychainStore.deletePrivateKey(tag: keyTag)
            throw CertificateError.identityCreationFailed
        }
        return (identity, certificateData)
    }

    /// Adds the certificate to Keychain and resolves its matching private key.
    /// An identity is the certificate/private-key pair; its certificate is
    /// uniquely located by the issuer and serial-number attributes.
    static func identity(certificate: SecCertificate) -> SecIdentity? {
        let addCertificate: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate
        ]
        let addStatus = SecItemAdd(addCertificate as CFDictionary, nil)
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else { return nil }

        guard let issuer = SecCertificateCopyNormalizedIssuerSequence(certificate),
              let serialNumber = SecCertificateCopySerialNumberData(certificate, nil) else {
            tvLog("Unable to read certificate issuer/serial for identity lookup", subsystem: "security")
            return nil
        }

        // iOS exposes identities through the Keychain query API. An identity
        // exists when the certificate public-key hash matches the private
        // key's application label.
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrIssuer as String: issuer,
            kSecAttrSerialNumber as String: serialNumber,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let identity = result as? SecIdentity else {
            tvLog("Unable to resolve certificate identity (OSStatus \(status))", subsystem: "security")
            return nil
        }
        return identity
    }

    static func certificateData(privateKey: SecKey, commonName: String) throws -> Data {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw CertificateError.signingFailed
        }
        let publicKeyBytes = try externalKeyBytes(publicKey)
        let serial = SerialNumber.random()
        let now = Date()
        let notAfter = now.addingTimeInterval(60 * 60 * 24 * 3650)

        var tbs: [UInt8] = []
        tbs.append(contentsOf: DER.contextSpecific(0, content: DER.integer(2)))
        tbs.append(contentsOf: DER.integer(serial))
        // ecdsa-with-SHA256: 1.2.840.10045.4.3.2
        tbs.append(contentsOf: DER.algorithmIdentifier(oid: [42, 134, 72, 206, 61, 4, 3, 2], nullParams: false))
        tbs.append(contentsOf: DER.name(commonName: commonName))
        tbs.append(contentsOf: DER.name(commonName: commonName))
        tbs.append(contentsOf: DER.sequence(content: DER.utcTime(now) + DER.utcTime(notAfter)))
        let spki = DER.sequence(content:
            DER.sequence(content: DER.oid([42, 134, 72, 206, 61, 2, 1]) + DER.oid([42, 134, 72, 206, 61, 3, 1, 7]))
            + DER.bitString(content: [0] + publicKeyBytes))
        tbs.append(contentsOf: spki)

        var signatureError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .ecdsaSignatureMessageX962SHA256,
            Data(tbs) as CFData,
            &signatureError) as Data? else {
            throw CertificateError.signingFailed
        }
        // SecKeyCreateSignature with X9.62 returns an ASN.1 DER ECDSA signature already.
        let derSignature = [UInt8](signature)
        let algorithm = DER.sequence(content: DER.oid([42, 134, 72, 206, 61, 4, 3, 2]))
        let certificate = DER.sequence(content: [UInt8](Data(tbs)) + algorithm + DER.bitString(content: [0] + derSignature))
        return Data(certificate)
    }

    private static func externalKeyBytes(_ key: SecKey) throws -> [UInt8] {
        var error: Unmanaged<CFError>?
        guard let data = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            throw CertificateError.signingFailed
        }
        return [UInt8](data)
    }
}

enum SerialNumber {
    static func random() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 8)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8(truncatingIfNeeded: index) &+ UInt8.random(in: 0...255)
            }
        }
        bytes[0] &= 0x7F
        if bytes[0] == 0 { bytes[0] = 1 }
        return bytes
    }
}

enum DER {
    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return [UInt8(0x80 | bytes.count)] + bytes
    }

    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func sequence(content: [UInt8]) -> [UInt8] { tlv(0x30, content) }
    static func set(content: [UInt8]) -> [UInt8] { tlv(0x31, content) }
    static func integer(_ value: [UInt8]) -> [UInt8] { tlv(0x02, value) }

    static func integer(_ value: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var v = value
        repeat {
            bytes.insert(UInt8(truncatingIfNeeded: v), at: 0)
            v >>= 8
        } while v != 0
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv(0x02, bytes)
    }

    static func unsignedInteger(bytes input: [UInt8]) -> [UInt8] {
        var bytes = input
        while bytes.first == 0 && bytes.count > 1 { bytes.removeFirst() }
        if bytes.first.map({ $0 & 0x80 != 0 }) == true { bytes.insert(0, at: 0) }
        if bytes.isEmpty { bytes = [0] }
        return tlv(0x02, bytes)
    }

    // Callers pass the already base-128 encoded OID content octets (not OID arcs).
    static func oid(_ encodedContent: [UInt8]) -> [UInt8] { tlv(0x06, encodedContent) }
    static func utf8String(_ value: String) -> [UInt8] { tlv(0x0C, [UInt8](Data(value.utf8))) }

    static func utcTime(_ date: Date) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyMMddHHmmss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return tlv(0x17, [UInt8](Data((formatter.string(from: date) + "Z").utf8)))
    }

    static func bitString(content: [UInt8]) -> [UInt8] { tlv(0x03, content) }
    static func null() -> [UInt8] { [0x05, 0x00] }

    static func name(commonName: String) -> [UInt8] {
        sequence(content: set(content: sequence(content: tlv(0x06, oidCN) + utf8String(commonName))))
    }

    private static let oidCN: [UInt8] = [0x55, 0x04, 0x03]

    static func algorithmIdentifier(oid components: [UInt8], nullParams: Bool) -> [UInt8] {
        sequence(content: oid(components) + (nullParams ? null() : []))
    }

    static func contextSpecific(_ index: UInt8, content: [UInt8]) -> [UInt8] {
        tlv(0xA0 | index, content)
    }
}
