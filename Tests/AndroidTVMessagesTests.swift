import XCTest
@testable import UniversalTVRemote

final class AndroidTVMessagesTests: XCTestCase {
    func testRejectsMalformedNestedPairingAcknowledgement() {
        // Field 4 is length-delimited; its nested payload contains an
        // unterminated varint tag.
        XCTAssertNil(AndroidTVMessages.parsePairing([0x22, 0x01, 0x80]))
    }

    func testRejectsMalformedNestedRemoteAcknowledgement() {
        // Field 3 is length-delimited; its nested payload contains an
        // unterminated varint tag.
        XCTAssertNil(AndroidTVMessages.parseRemote([0x1A, 0x01, 0x80]))
    }
}
