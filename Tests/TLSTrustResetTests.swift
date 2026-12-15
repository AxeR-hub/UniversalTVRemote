import XCTest
@testable import UniversalTVRemote

final class TLSTrustResetTests: XCTestCase {
    @MainActor
    func testSamsungTrustResetRemovesOnlyItsTLSFingerprint() throws {
        let host = "tls-reset-\\(UUID().uuidString.lowercased())"
        let tizenPin = "tls.pin.\\(host).8002"
        let webOSPin = "tls.pin.\\(host).3001"
        let credentials = "credentials.test.\\(host)"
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
}
