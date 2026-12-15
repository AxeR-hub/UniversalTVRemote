import XCTest
@testable import UniversalTVRemote

final class AndroidTVMessagesTests: XCTestCase {

    func testPairingRequestUsesPoloV2OuterFields() {
        let message = AndroidTVMessages.pairingRequest(serviceName: "atvremote", clientName: "UniRemote")
        var reader = Protobuf.Reader([UInt8](message))
        var fields: [Int] = []
        XCTAssertTrue(reader.forEachField { reader, field, wire in
            fields.append(field)
            return reader.skip(wire: wire)
        })
        XCTAssertEqual(fields, [1, 2, 10])
    }

    func testPairingFramesUseVarintLengthPrefix() {
        XCTAssertEqual(
            [UInt8](AndroidTVMessages.framed(Data([0x08, 0x01]))),
            [0x02, 0x08, 0x01]
        )
    }

    func testPairingOptionsRequestSixCharacterHexCode() {
        let message = AndroidTVMessages.pairingOption()
        var outer = Protobuf.Reader([UInt8](message))
        var options: [UInt8]?
        XCTAssertTrue(outer.forEachField { reader, field, wire in
            if field == AndroidTVPairingField.options {
                options = reader.readLengthDelimited()
                return options != nil
            }
            return reader.skip(wire: wire)
        })
        let bytes = try! XCTUnwrap(options)
        var reader = Protobuf.Reader(bytes)
        var encoding: [UInt8]?
        var role: UInt64?
        XCTAssertTrue(reader.forEachField { reader, field, wire in
            if field == 1 {
                encoding = reader.readLengthDelimited()
                return encoding != nil
            }
            if field == 3 {
                role = reader.readVarint()
                return role != nil
            }
            return reader.skip(wire: wire)
        })
        XCTAssertEqual(role, 1)
        var encodingReader = Protobuf.Reader(try! XCTUnwrap(encoding))
        var values: [UInt64] = []
        XCTAssertTrue(encodingReader.forEachField { reader, _, wire in
            guard wire == .varint, let value = reader.readVarint() else { return false }
            values.append(value)
            return true
        })
        XCTAssertEqual(values, [3, 6])
    }

    func testImeBatchEditUsesUTF16OffsetsForEmoji() {
        let text = "😀"
        let utf16Length = Int32(text.utf16.count)
        let textObject = Protobuf.int32(field: 1, utf16Length)
            + Protobuf.int32(field: 2, utf16Length)
            + Protobuf.string(field: 3, text)
        let editInfo = Protobuf.int32(field: 1, 1)
            + Protobuf.message(field: 2, textObject)
        let batch = Protobuf.int32(field: 1, 0)
            + Protobuf.int32(field: 2, 0)
            + Protobuf.message(field: 3, editInfo)
        let expected = Data(Protobuf.message(field: AndroidTVRemoteField.remoteImeBatchEdit, batch))

        XCTAssertEqual(AndroidTVMessages.remoteImeBatchEdit(text), expected)
    }

    func testRejectsMalformedNestedPairingAcknowledgement() {
        // Field 11 is length-delimited; its nested payload contains an
        // unterminated varint tag.
        XCTAssertNil(AndroidTVMessages.parsePairing([0x5A, 0x01, 0x80]))
    }

    func testRejectsMalformedNestedRemoteAcknowledgement() {
        // Field 3 is length-delimited; its nested payload contains an
        // unterminated varint tag.
        XCTAssertNil(AndroidTVMessages.parseRemote([0x1A, 0x01, 0x80]))
    }
}
