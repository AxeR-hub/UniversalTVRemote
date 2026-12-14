import Foundation
import Security

enum CertificateError: Error {
    case keyGenerationFailed
    case signingFailed
    case identityCreationFailed
}

enum SelfSignedCertificate {
    static func createIdentity(commonName: String) throws -> (identity: SecIdentity, certificateData: Data) {
        let tag = "tvremote.client.\(UUID().uuidString)"
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: Data(tag.utf8)
        ]
        var keyError: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &keyError) else {
            throw CertificateError.keyGenerationFailed
        }
        let certificateData = try certificateData(privateKey: privateKey, commonName: commonName)
        guard let certificate = SecCertificateCreateWithData(nil, certificateData as CFData),
              let identity = identity(certificate: certificate) else {
            throw CertificateError.identityCreationFailed
        }
        return (identity, certificateData)
    }

    static func identity(certificate: SecCertificate) -> SecIdentity? {
        let addCertificate: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate
        ]
        SecItemDelete(addCertificate as CFDictionary)
        guard SecItemAdd(addCertificate as CFDictionary, nil) == errSecSuccess else { return nil }

        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecMatchIssuers as String: [SecCertificateCopyData(certificate)] as CFArray,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let identity = result else { return nil }
        return (identity as! SecIdentity)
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
        tbs.append(contentsOf: DER.algorithmIdentifier(oid: [42, 134, 72, 206, 61, 3, 2], nullParams: false))
        tbs.append(contentsOf: DER.sequence(content: DER.name(commonName: commonName)))
        tbs.append(contentsOf: DER.sequence(content: DER.name(commonName: commonName)))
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
        let derSignature = try ecdsaDERSignature(raw: [UInt8](signature))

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

    private static func ecdsaDERSignature(raw: [UInt8]) throws -> [UInt8] {
        let half = raw.count / 2
        let r = DER.unsignedInteger(bytes: Array(raw[0..<half]))
        let s = DER.unsignedInteger(bytes: Array(raw[half...]))
        return DER.sequence(content: r + s)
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
        if count < 0x80 {
            return [UInt8(count)]
        }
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

    static func sequence(content: [UInt8]) -> [UInt8] {
        tlv(0x30, content)
    }

    static func set(content: [UInt8]) -> [UInt8] {
        tlv(0x31, content)
    }

    static func integer(_ value: [UInt8]) -> [UInt8] {
        tlv(0x02, value)
    }

    static func integer(_ value: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var v = value
        repeat {
            bytes.insert(UInt8(truncatingIfNeeded: v), at: 0)
            v >>= 8
        } while v != 0
        if bytes[0] & 0x80 != 0 {
            bytes.insert(0, at: 0)
        }
        return tlv(0x02, bytes)
    }

    static func unsignedInteger(bytes input: [UInt8]) -> [UInt8] {
        var bytes = input
        while bytes.first == 0 && bytes.count > 1 {
            bytes.removeFirst()
        }
        if bytes.first.map({ $0 & 0x80 != 0 }) == true {
            bytes.insert(0, at: 0)
        }
        if bytes.isEmpty { bytes = [0] }
        return tlv(0x02, bytes)
    }

    static func oid(_ components: [UInt8]) -> [UInt8] {
        var content: [UInt8] = [UInt8(components[0] * 40 + components[1])]
        for component in components.dropFirst(2) {
            encodeBase128(component, into: &content)
        }
        return tlv(0x06, content)
    }

    private static func encodeBase128(_ value: UInt8, into out: inout [UInt8]) {
        if value < 0x80 {
            out.append(value)
            return
        }
        out.append(0x80 | (value >> 7))
        out.append(value & 0x7F)
    }

    static func utf8String(_ value: String) -> [UInt8] {
        tlv(0x0C, [UInt8](Data(value.utf8)))
    }

    static func utcTime(_ date: Date) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyMMddHHmmss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let text = formatter.string(from: date) + "Z"
        return tlv(0x17, [UInt8](Data(text.utf8)))
    }

    static func bitString(content: [UInt8]) -> [UInt8] {
        tlv(0x03, content)
    }

    static func null() -> [UInt8] {
        [0x05, 0x00]
    }

    static func name(commonName: String) -> [UInt8] {
        sequence(content: set(content: sequence(content: tlv(0x06, oidCN) + utf8String(commonName))))
    }

    private static let oidCN: [UInt8] = [0x55, 0x04, 0x03]

    static func algorithmIdentifier(oid components: [UInt8], nullParams: Bool) -> [UInt8] {
        let params: [UInt8] = nullParams ? null() : []
        return sequence(content: oid(components) + params)
    }

    static func contextSpecific(_ index: UInt8, content: [UInt8]) -> [UInt8] {
        tlv(0xA0 | index, content)
    }
}
