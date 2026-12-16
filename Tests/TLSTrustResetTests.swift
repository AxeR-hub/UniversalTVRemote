import XCTest
import Security
@testable import UniversalTVRemote

final class TLSTrustResetTests: XCTestCase {
    @MainActor
    func testSamsungTrustResetRemovesOnlyItsTLSFingerprint() throws {
        let host = "tls-reset-\(UUID().uuidString.lowercased())"
        let tizenPin = "tls.pin.\(host).8002"
        let webOSPin = "tls.pin.\(host).3001"
        let credentials = "credentials.test.\(host)"
        defer {
            KeychainStore.remove(account: tizenPin)
            KeychainStore.remove(account: webOSPin)
            KeychainStore.remove(account: credentials)
        }

        try KeychainStore.setString("old-samsung-certificate", account: tizenPin)
        try KeychainStore.setString("keep-webos-certificate", account: webOSPin)
        try KeychainStore.setString("keep-pairing-token", account: credentials)

        let device = TVDevice(name: "Test Samsung", host: host, port: 8001, kind: .tizen)
        DeviceStore.shared.resetTLSTrust(for: device)

        XCTAssertNil(KeychainStore.getString(account: tizenPin))
        XCTAssertEqual(KeychainStore.getString(account: webOSPin), "keep-webos-certificate")
        XCTAssertEqual(KeychainStore.getString(account: credentials), "keep-pairing-token")
    }

    func testTrustIsStoredOnlyAfterPairingAndAppliesToControlPort() throws {
        let host = "test-\(UUID().uuidString.lowercased()).local"
        let account = "tls.pin.\(host).6467"
        let keyTag = "test.pairing.\(UUID().uuidString)"
        let (_, data) = try SelfSignedCertificate.createIdentity(commonName: host, keyTag: keyTag)
        defer {
            KeychainStore.remove(account: account)
            KeychainStore.removeCertificate(data: data)
            KeychainStore.deletePrivateKey(tag: keyTag)
        }
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, data as CFData))
        var result: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(
            certificate, SecPolicyCreateSSL(true, host as CFString), &result
        ), errSecSuccess)
        let trust = try XCTUnwrap(result)

        let abandonedPairing = TLSPinning(allowsPairing: true)
        XCTAssertTrue(abandonedPairing.verify(serverTrust: trust, host: host, port: 6467))
        XCTAssertNil(try KeychainStore.trustRecord(account: account))

        let control = TLSPinning(previouslyPairedPort: 6467)
        XCTAssertFalse(control.verify(serverTrust: trust, host: host, port: 6466))
        let acceptedPairing = TLSPinning(allowsPairing: true)
        XCTAssertTrue(acceptedPairing.verify(serverTrust: trust, host: host, port: 6467))
        try acceptedPairing.confirmPairing()
        XCTAssertNotNil(try KeychainStore.trustRecord(account: account))
        XCTAssertTrue(control.verify(serverTrust: trust, host: host, port: 6466))
        XCTAssertThrowsError(try TLSPinning.commit(record: "different", account: account))
    }

    func testFirstUseTrustCannotOverwriteExistingRecord() throws {
        let account = "tls.test.\(UUID().uuidString)"
        defer { KeychainStore.remove(account: account) }

        XCTAssertNil(try KeychainStore.trustRecord(account: account))
        XCTAssertTrue(try KeychainStore.insertTrustRecord("first", account: account))
        XCTAssertFalse(try KeychainStore.insertTrustRecord("second", account: account))
        XCTAssertEqual(try KeychainStore.trustRecord(account: account), "first")
    }
}
