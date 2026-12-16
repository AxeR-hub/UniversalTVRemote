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

    func testAndroidTVAppShortcutsUseDeepLinksInsteadOfPackageNames() {
        XCTAssertEqual(AndroidTVRemote2Driver.appLink(for: .youtube), "https://www.youtube.com")
        XCTAssertEqual(AndroidTVRemote2Driver.appLink(for: .netflix), "https://www.netflix.com/title")
        XCTAssertEqual(AndroidTVRemote2Driver.appLink(for: .primeVideo), "https://app.primevideo.com")
        XCTAssertEqual(AndroidTVRemote2Driver.appLink(for: .spotify), "spotify://")
        XCTAssertEqual(AndroidTVRemote2Driver.appLink(for: .browser), "https://www.google.com")
        XCTAssertNil(AndroidTVRemote2Driver.appLink(for: .settings))
    }

    func testSettingsCommandUsesAndroidKeyEventNotAppLinkLaunch() {
        let expectedPayload = Protobuf.int32(field: 1, 176)
            + Protobuf.int32(field: 2, AndroidTVRemoteDirection.short)
        let expected = Data(Protobuf.message(
            field: AndroidTVRemoteField.remoteKeyInject,
            expectedPayload
        ))
        XCTAssertEqual(
            AndroidTVMessages.remoteKeyInject(keyCode: AndroidTVKeyCode.settings),
            expected
        )
    }

    func testConfigureParsesTVModelAndVendor() throws {
        let details = Protobuf.string(field: 1, "UnionTV")
            + Protobuf.string(field: 2, "TCL")
            + Protobuf.int32(field: 3, 1)
        let configure = Protobuf.int32(field: 1, 7) + Protobuf.message(field: 2, details)
        let message = try XCTUnwrap(AndroidTVMessages.parseRemote(Protobuf.message(
            field: AndroidTVRemoteField.remoteConfigure, configure
        )))
        XCTAssertEqual(message.featureMask, 7)
        XCTAssertEqual(message.deviceModel, "UnionTV")
        XCTAssertEqual(message.deviceVendor, "TCL")
    }

    func testNativeMenuKeySendsDownAndUpInOrder() {
        for (key, code) in [(AndroidTVKeyCode.tclSettings, Int32(4077)), (AndroidTVKeyCode.tvInput, 178)] {
            let expected = [Int32(1), 2].reduce(into: Data()) { result, direction in
                let payload = Protobuf.int32(field: 1, code) + Protobuf.int32(field: 2, direction)
                result.append(AndroidTVMessages.framed(Data(Protobuf.message(field: 10, payload))))
            }
            XCTAssertEqual(AndroidTVMessages.framedKeyPress(keyCode: key), expected)
        }
    }

    func testSourceUsesInputPickerKey() {
        XCTAssertEqual(AndroidTVKeyCode.code(for: .source), 178)
    }

    func testFocusedIMECountersSurviveAnOlderBatchUpdate() throws {
        let status = Protobuf.int32(field: 1, 17)
        let app = Protobuf.int32(field: 1, 23)
        let focus = Protobuf.message(field: 20,
            Protobuf.message(field: 1, app) + Protobuf.message(field: 2, status))
        let batch = Protobuf.message(field: 21,
            Protobuf.int32(field: 1, 4) + Protobuf.int32(field: 2, 5))
        var ime = AndroidTVIMEState()
        XCTAssertFalse(ime.hasField)
        ime.update(from: try XCTUnwrap(AndroidTVMessages.parseRemote(focus)))
        ime.update(from: try XCTUnwrap(AndroidTVMessages.parseRemote(batch)))
        XCTAssertTrue(ime.hasField)
        XCTAssertEqual(ime.counter, 23)
        XCTAssertEqual(ime.fieldCounter, 17)

        let blur = Protobuf.message(field: 20, Protobuf.message(field: 1, app))
        ime.update(from: try XCTUnwrap(AndroidTVMessages.parseRemote(blur)))
        XCTAssertFalse(ime.hasField)
    }

    func testImeBatchEditUsesProtocolCountersAndUTF16InsertionOffset() {
        let text = "A🙂Б"
        // A + supplementary-plane emoji + Cyrillic letter = 4 UTF-16 code units.
        let textObject = Protobuf.int32(field: 1, 4)
            + Protobuf.int32(field: 2, 4)
            + Protobuf.string(field: 3, text)
        let editInfo = Protobuf.int32(field: 1, 1)
            + Protobuf.message(field: 2, textObject)
        let batch = Protobuf.int32(field: 1, 23) // IME text counter
            + Protobuf.int32(field: 2, 17) // focused field id
            + Protobuf.message(field: 3, editInfo)
        let expected = Data(Protobuf.message(field: AndroidTVRemoteField.remoteImeBatchEdit, batch))

        XCTAssertEqual(
            AndroidTVMessages.remoteImeBatchEdit(
                text,
                imeCounter: 23,
                fieldCounter: 17
            ),
            expected
        )
    }

    func testParsesAndroidTVImeFocusCountersAndSelection() {
        let appInfo = Protobuf.int32(field: 1, 23)
        let textStatus = Protobuf.int32(field: 1, 17)
            + Protobuf.string(field: 2, "abc")
            + Protobuf.int32(field: 3, 2)
            + Protobuf.int32(field: 4, 3)
        let imeKeyInject = Protobuf.message(field: 1, appInfo)
            + Protobuf.message(field: 2, textStatus)
        let message = [UInt8](Protobuf.message(
            field: AndroidTVRemoteField.remoteImeKeyInject,
            imeKeyInject
        ))

        let parsed = try! XCTUnwrap(AndroidTVMessages.parseRemote(message))
        XCTAssertEqual(parsed.imeCounter, 23)
        XCTAssertEqual(parsed.imeFieldCounter, 17)
        XCTAssertEqual(parsed.fieldText, "abc")
        XCTAssertEqual(parsed.selectionStart, 2)
        XCTAssertEqual(parsed.selectionEnd, 3)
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
