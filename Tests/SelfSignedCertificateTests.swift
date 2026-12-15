import XCTest
import Security
@testable import UniversalTVRemote

final class SelfSignedCertificateTests: XCTestCase {
    func testGeneratedCertificateResolvesToItsPrivateKeyIdentity() throws {
        let keyTag = "test.tvremote.\(UUID().uuidString)"
        let (identity, certificateData) = try SelfSignedCertificate.createIdentity(
            commonName: "TVRemote-Test",
            keyTag: keyTag
        )
        defer {
            KeychainStore.removeCertificate(data: certificateData)
            KeychainStore.deletePrivateKey(tag: keyTag)
        }

        let certificate = try XCTUnwrap(
            SecCertificateCreateWithData(nil, certificateData as CFData)
        )
        let resolvedIdentity = try XCTUnwrap(
            SelfSignedCertificate.identity(certificate: certificate, privateKeyTag: keyTag)
        )

        let originalPrivateKey = try privateKey(from: identity)
        let resolvedPrivateKey = try privateKey(from: resolvedIdentity)
        XCTAssertEqual(
            try externalRepresentation(of: resolvedPrivateKey),
            try externalRepresentation(of: originalPrivateKey),
            "Resolved identity must contain the exact private key that signed the certificate."
        )
    }

    func testIdentityLookupIsIdempotentForStoredCertificate() throws {
        let keyTag = "test.tvremote.\(UUID().uuidString)"
        let (_, certificateData) = try SelfSignedCertificate.createIdentity(
            commonName: "TVRemote-Idempotency-Test",
            keyTag: keyTag
        )
        defer {
            KeychainStore.removeCertificate(data: certificateData)
            KeychainStore.deletePrivateKey(tag: keyTag)
        }

        let certificate = try XCTUnwrap(
            SecCertificateCreateWithData(nil, certificateData as CFData)
        )
        let first = try XCTUnwrap(SelfSignedCertificate.identity(certificate: certificate, privateKeyTag: keyTag))
        let second = try XCTUnwrap(SelfSignedCertificate.identity(certificate: certificate, privateKeyTag: keyTag))

        XCTAssertEqual(
            try externalRepresentation(of: privateKey(from: first)),
            try externalRepresentation(of: privateKey(from: second))
        )
    }


    func testGeneratedCertificateUsesRSA2048AndExposesPairingNumbers() throws {
        let keyTag = "test.tvremote.rsa.\(UUID().uuidString)"
        let (identity, certificateData) = try SelfSignedCertificate.createIdentity(
            commonName: "TVRemote-RSA-Test",
            keyTag: keyTag
        )
        defer {
            KeychainStore.removeCertificate(data: certificateData)
            KeychainStore.deletePrivateKey(tag: keyTag)
        }

        var certificate: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(identity, &certificate), errSecSuccess)
        let unwrapped = try XCTUnwrap(certificate)
        let numbers = try SelfSignedCertificate.rsaPublicKeyNumbers(from: unwrapped)
        XCTAssertEqual(numbers.modulus.count, 256)
        XCTAssertEqual(numbers.exponent, [0x01, 0x00, 0x01])
    }

    private func privateKey(from identity: SecIdentity) throws -> SecKey {
        var key: SecKey?
        XCTAssertEqual(SecIdentityCopyPrivateKey(identity, &key), errSecSuccess)
        return try XCTUnwrap(key)
    }

    private func externalRepresentation(of key: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        return try XCTUnwrap(SecKeyCopyExternalRepresentation(key, &error) as Data?)
    }
}
