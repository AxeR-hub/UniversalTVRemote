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
            SelfSignedCertificate.identity(certificate: certificate)
        )

        var originalPrivateKey: SecKey?
        var resolvedPrivateKey: SecKey?
        XCTAssertEqual(SecIdentityCopyPrivateKey(identity, &originalPrivateKey), errSecSuccess)
        XCTAssertEqual(SecIdentityCopyPrivateKey(resolvedIdentity, &resolvedPrivateKey), errSecSuccess)
        XCTAssertNotNil(originalPrivateKey)
        XCTAssertNotNil(resolvedPrivateKey)
    }
}
