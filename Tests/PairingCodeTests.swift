import XCTest
@testable import UniversalTVRemote

final class PairingCodeTests: XCTestCase {
    func testAndroidTVRemote2RequiresExactlySixHexadecimalCharacters() {
        let kind = DriverKind.androidTV2

        XCTAssertEqual(kind.pairingCodeLength, 6)
        XCTAssertEqual(kind.normalizedPairingCode("a1b2c3"), "A1B2C3")
        XCTAssertEqual(kind.normalizedPairingCode(" a1b2c3\n"), "A1B2C3")
        XCTAssertEqual(kind.normalizedPairingCode("a1-b2-c3"), "")
        XCTAssertEqual(kind.normalizedPairingCode("a1b2c3-extra"), "")
        XCTAssertEqual(kind.normalizedPairingCode("12G456"), "")
        XCTAssertEqual(kind.normalizedPairingCode("12345"), "")
        XCTAssertEqual(kind.normalizedPairingCode("1234567"), "")
    }

    func testLegacyAnymoteRequiresExactlyFourHexadecimalCharacters() {
        let kind = DriverKind.androidTVLegacy

        XCTAssertEqual(kind.pairingCodeLength, 4)
        XCTAssertEqual(kind.normalizedPairingCode("a1b2"), "A1B2")
        XCTAssertEqual(kind.normalizedPairingCode("a1b2c3"), "")
        XCTAssertEqual(kind.normalizedPairingCode("12G4"), "")
        XCTAssertEqual(kind.normalizedPairingCode("123"), "")
        XCTAssertEqual(kind.normalizedPairingCode("12345"), "")
    }

    func testNonAndroidDriversDoNotAcceptPairingCodes() {
        XCTAssertEqual(DriverKind.webOS.pairingCodeLength, 0)
        XCTAssertEqual(DriverKind.webOS.normalizedPairingCode("123456"), "")
        XCTAssertEqual(DriverKind.tizen.normalizedPairingCode("1234"), "")
        XCTAssertEqual(DriverKind.dlna.normalizedPairingCode("1234"), "")
    }
}
