import XCTest
@testable import UniversalTVRemote

final class PairingCodeTests: XCTestCase {
    func testAndroidTVRemote2RequiresSixHexadecimalCharacters() {
        let kind = DriverKind.androidTV2

        XCTAssertEqual(kind.pairingCodeLength, 6)
        XCTAssertEqual(kind.normalizedPairingCode("a1b2c3"), "A1B2C3")
        XCTAssertEqual(kind.normalizedPairingCode("a1-b2-c3-extra"), "A1B2C3")
        XCTAssertEqual(kind.normalizedPairingCode("12G456"), "12456")
    }

    func testLegacyAnymoteRequiresFourHexadecimalCharacters() {
        let kind = DriverKind.androidTVLegacy

        XCTAssertEqual(kind.pairingCodeLength, 4)
        XCTAssertEqual(kind.normalizedPairingCode("a1b2c3"), "A1B2")
    }

    func testNonAndroidDriversDoNotAcceptPairingCodes() {
        XCTAssertEqual(DriverKind.webOS.pairingCodeLength, 0)
        XCTAssertEqual(DriverKind.webOS.normalizedPairingCode("123456"), "")
    }
}
