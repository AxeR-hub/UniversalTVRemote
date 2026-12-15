import Foundation
import Security

enum CertificateError: LocalizedError {
    case keyGenerationFailed
    case signingFailed
    case identityCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case .keyGenerationFailed: return "Не удалось создать RSA-ключ"
        case .signingFailed: return "Не удалось сформировать X.509 сертификат"
        case .identityCreationFailed(let reason): return "Не удалось создать TLS identity: \(reason)"
        }
    }
}

enum SelfSignedCertificate {
    static func createIdentity(commonName: String, keyTag: String) throws -> (identity: SecIdentity, certificateData: Data) {
        let privateKeyAttributes: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: Data(keyTag.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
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
            throw CertificateError.identityCreationFailed("SecCertificateCreateWithData вернул nil")
        }
        do {
            let identity = try identity(certificate: certificate, privateKeyTag: keyTag)
            return (identity, certificateData)
        } catch {
            KeychainStore.removeCertificate(data: certificateData)
            KeychainStore.deletePrivateKey(tag: keyTag)
            throw error
        }
    }

    /// Adds the certificate and resolves the iOS Keychain identity that
    /// pairs its public-key hash with the tagged private key.
    static func identity(certificate: SecCertificate,
                         privateKeyTag: String) throws -> SecIdentity {
        let label = "UniversalTVRemote.\(privateKeyTag)"
        let addCertificate: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: label
        ]
        let addStatus = SecItemAdd(addCertificate as CFDictionary, nil)
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
            throw CertificateError.identityCreationFailed("добавление сертификата в Keychain: OSStatus \(addStatus)")
        }

        guard let privateKey = KeychainStore.loadPrivateKey(tag: privateKeyTag) else {
            throw CertificateError.identityCreationFailed("закрытый ключ с тегом \(privateKeyTag) не найден в Keychain")
        }
        guard let keyAttributes = SecKeyCopyAttributes(privateKey) as? [String: Any] else {
            throw CertificateError.identityCreationFailed("SecKeyCopyAttributes не вернул атрибуты закрытого ключа")
        }
        guard let applicationLabel = keyAttributes[kSecAttrApplicationLabel as String] as? Data else {
            throw CertificateError.identityCreationFailed("у закрытого ключа отсутствует kSecAttrApplicationLabel")
        }

        let certificateQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: label,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var certificateResult: CFTypeRef?
        let certificateStatus = SecItemCopyMatching(certificateQuery as CFDictionary, &certificateResult)
        guard certificateStatus == errSecSuccess else {
            throw CertificateError.identityCreationFailed("чтение атрибутов сертификата: OSStatus \(certificateStatus)")
        }
        guard let certificateAttributes = certificateResult as? [String: Any] else {
            throw CertificateError.identityCreationFailed("Keychain вернул неверный формат атрибутов сертификата")
        }
        guard let issuer = certificateAttributes[kSecAttrIssuer as String] as? Data,
              let serialNumber = certificateAttributes[kSecAttrSerialNumber as String] as? Data else {
            throw CertificateError.identityCreationFailed("в Keychain-сертификате отсутствуют issuer/serialNumber")
        }
        guard let publicKeyHash = certificateAttributes[kSecAttrPublicKeyHash as String] as? Data else {
            throw CertificateError.identityCreationFailed("Keychain не вернул kSecAttrPublicKeyHash сертификата")
        }
        guard publicKeyHash == applicationLabel else {
            throw CertificateError.identityCreationFailed("хэш открытого ключа сертификата не совпадает с application label закрытого ключа")
        }

        let labelQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnRef as String: true
        ]
        var identityResult: CFTypeRef?
        let labelStatus = SecItemCopyMatching(labelQuery as CFDictionary, &identityResult)
        if labelStatus == errSecSuccess, let identity = identityResult as? SecIdentity {
            return identity
        }

        let persistentQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrIssuer as String: issuer,
            kSecAttrSerialNumber as String: serialNumber,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnPersistentRef as String: true
        ]
        var persistentResult: CFTypeRef?
        let persistentStatus = SecItemCopyMatching(persistentQuery as CFDictionary, &persistentResult)
        guard persistentStatus == errSecSuccess else {
            throw CertificateError.identityCreationFailed("поиск persistent identity: label OSStatus \(labelStatus), persistent OSStatus \(persistentStatus)")
        }

        let identityQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrIssuer as String: issuer,
            kSecAttrSerialNumber as String: serialNumber,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(identityQuery as CFDictionary, &result)
        guard status == errSecSuccess else {
            throw CertificateError.identityCreationFailed("получение SecIdentity: OSStatus \(status)")
        }
        guard let identity = result as? SecIdentity else {
            throw CertificateError.identityCreationFailed("Keychain вернул объект, который не является SecIdentity")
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
        // sha256WithRSAEncryption: 1.2.840.113549.1.1.11
        let signatureOID: [UInt8] = [42, 134, 72, 134, 247, 13, 1, 1, 11]
        tbs.append(contentsOf: DER.algorithmIdentifier(oid: signatureOID, nullParams: true))
        tbs.append(contentsOf: DER.name(commonName: commonName))
        tbs.append(contentsOf: DER.name(commonName: commonName))
        tbs.append(contentsOf: DER.sequence(content: DER.utcTime(now) + DER.utcTime(notAfter)))
        // SubjectPublicKeyInfo for rsaEncryption contains a DER PKCS#1
        // RSAPublicKey structure inside the BIT STRING.
        let rsaEncryptionOID: [UInt8] = [42, 134, 72, 134, 247, 13, 1, 1, 1]
        let spki = DER.sequence(content:
            DER.algorithmIdentifier(oid: rsaEncryptionOID, nullParams: true)
            + DER.bitString(content: [0] + publicKeyBytes))
        tbs.append(contentsOf: spki)

        var signatureError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            Data(tbs) as CFData,
            &signatureError) as Data? else {
            throw CertificateError.signingFailed
        }
        let algorithm = DER.algorithmIdentifier(oid: signatureOID, nullParams: true)
        let certificate = DER.sequence(content: [UInt8](Data(tbs)) + algorithm + DER.bitString(content: [0] + [UInt8](signature)))
        return Data(certificate)
    }

    static func rsaPublicKeyNumbers(from certificate: SecCertificate) throws -> (modulus: [UInt8], exponent: [UInt8]) {
        guard let publicKey = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(publicKey) as? [String: Any],
              (attributes[kSecAttrKeyType as String] as? String) == (kSecAttrKeyTypeRSA as String) else {
            throw CertificateError.signingFailed
        }
        let encoded = try externalKeyBytes(publicKey)
        guard let numbers = DER.rsaPublicKeyNumbers(encoded) else {
            throw CertificateError.signingFailed
        }
        return numbers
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

    static func rsaPublicKeyNumbers(_ encoded: [UInt8]) -> (modulus: [UInt8], exponent: [UInt8])? {
        var offset = 0
        guard let sequence = readTLV(encoded, offset: &offset), sequence.tag == 0x30,
              offset == encoded.count else { return nil }
        var innerOffset = 0
        guard let modulus = readTLV(sequence.value, offset: &innerOffset), modulus.tag == 0x02,
              let exponent = readTLV(sequence.value, offset: &innerOffset), exponent.tag == 0x02,
              innerOffset == sequence.value.count else { return nil }
        return (unsigned(modulus.value), unsigned(exponent.value))
    }

    private static func unsigned(_ bytes: [UInt8]) -> [UInt8] {
        var value = bytes
        while value.count > 1 && value.first == 0 { value.removeFirst() }
        return value
    }

    private static func readTLV(_ bytes: [UInt8], offset: inout Int) -> (tag: UInt8, value: [UInt8])? {
        guard offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        offset += 1
        let firstLength = bytes[offset]
        offset += 1
        let length: Int
        if firstLength & 0x80 == 0 {
            length = Int(firstLength)
        } else {
            let count = Int(firstLength & 0x7F)
            guard count > 0, count <= MemoryLayout<Int>.size, offset + count <= bytes.count else { return nil }
            var decoded = 0
            for _ in 0..<count {
                guard decoded <= (Int.max >> 8) else { return nil }
                decoded = (decoded << 8) | Int(bytes[offset])
                offset += 1
            }
            length = decoded
        }
        guard length >= 0, offset + length <= bytes.count else { return nil }
        let value = Array(bytes[offset..<(offset + length)])
        offset += length
        return (tag, value)
    }
}
