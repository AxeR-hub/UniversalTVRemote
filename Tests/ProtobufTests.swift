import XCTest
@testable import UniversalTVRemote

final class ProtobufTests: XCTestCase {
    func testRejectsFieldNumberZero() {
        var reader = Protobuf.Reader([0x00])
        XCTAssertNil(reader.readTag())
    }

    func testRejectsFieldNumberAboveProtocolMaximum() {
        // (0x20000000 << 3) encoded as a protobuf tag.
        var reader = Protobuf.Reader([0x80, 0x80, 0x80, 0x80, 0x10])
        XCTAssertNil(reader.readTag())
    }

    func testRejectsVarintLongerThanTenBytes() {
        var reader = Protobuf.Reader(Array(repeating: 0x80, count: 11))
        XCTAssertNil(reader.readVarint())
    }

    func testRejectsOverflowInTenthVarintByte() {
        var reader = Protobuf.Reader(
            Array(repeating: 0x80, count: 9) + [0x02]
        )
        XCTAssertNil(reader.readVarint())
    }

    func testAcceptsMaximumWidthUInt64Varint() {
        var reader = Protobuf.Reader(
            Array(repeating: 0xFF, count: 9) + [0x01]
        )
        XCTAssertEqual(reader.readVarint(), UInt64.max)
        XCTAssertTrue(reader.isAtEnd)
    }

    func testRejectsTruncatedLengthDelimitedField() {
        XCTAssertFalse(Protobuf.parsesCompletely([0x0A, 0x05, 0x41]))
    }

    func testAcceptsCompleteLengthDelimitedField() {
        XCTAssertTrue(Protobuf.parsesCompletely([0x0A, 0x02, 0x41, 0x42]))
    }
}
