import XCTest
import CryptoKit
@testable import UniversalTVRemote

final class AndroidTVLegacyProtocolTests: XCTestCase {
    func testPairingRequestUsesBigEndianLengthPrefixedJSON() throws {
        let frame = try AndroidTVLegacyMessages.pairingRequest(clientName: "UniRemote")
        let bytes = [UInt8](frame)
        let length = (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        XCTAssertEqual(Int(length), bytes.count - 4)

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(bytes.dropFirst(4))) as? [String: Any]
        )
        XCTAssertEqual(object["protocol_version"] as? Int, 1)
        XCTAssertEqual(object["type"] as? Int, 10)
        XCTAssertEqual(object["status"] as? Int, 200)
        let payload = try XCTUnwrap(object["payload"] as? [String: Any])
        XCTAssertEqual(payload["service_name"] as? String, "androidtvremote")
        XCTAssertEqual(payload["client_name"] as? String, "UniRemote")
    }

    func testOptionsAdvertiseFourCharacterHexEncoding() throws {
        let frame = try AndroidTVLegacyMessages.options()
        let bytes = [UInt8](frame)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(bytes.dropFirst(4))) as? [String: Any]
        )
        let payload = try XCTUnwrap(object["payload"] as? [String: Any])
        XCTAssertEqual(payload["preferred_role"] as? Int, 1)
        let inputs = try XCTUnwrap(payload["input_encodings"] as? [[String: Int]])
        let outputs = try XCTUnwrap(payload["output_encodings"] as? [[String: Int]])
        XCTAssertEqual(inputs.first?["symbol_length"], 4)
        XCTAssertEqual(inputs.first?["type"], 3)
        XCTAssertEqual(outputs.first?["symbol_length"], 4)
        XCTAssertEqual(outputs.first?["type"], 3)
    }

    func testLegacyKeyFramesHaveExpectedHeaderAndPayloadLength() {
        let down = [UInt8](AndroidTVLegacyMessages.key(code: 23, down: true))
        let up = [UInt8](AndroidTVLegacyMessages.key(code: 23, down: false))

        XCTAssertEqual(down.count, 20)
        XCTAssertEqual(up.count, 20)
        XCTAssertEqual(Array(down.prefix(4)), [1, 2, 0, 16])
        XCTAssertEqual(Array(up.prefix(4)), [1, 2, 0, 16])
        XCTAssertEqual(down.last, 23)
        XCTAssertEqual(up.last, 23)
        XCTAssertNotEqual(down, up)
    }

    func testPairingSecretDerivationUsesChecksumAndNonceBytes() throws {
        let clientModulus: [UInt8] = [0x11, 0x22, 0x33]
        let serverModulus: [UInt8] = [0x44, 0x55, 0x66]
        let nonce: UInt8 = 0x7A
        var input = Data(clientModulus)
        input.append(contentsOf: [0x01, 0x00, 0x01])
        input.append(contentsOf: serverModulus)
        input.append(contentsOf: [0x01, 0x00, 0x01])
        input.append(nonce)
        let expected = [UInt8](SHA256.hash(data: input))
        let pin = String(format: "%02X%02X", expected[0], nonce)

        let actual = try AndroidTVLegacyMessages.secretDigest(
            pin: pin,
            clientModulus: clientModulus,
            serverModulus: serverModulus
        )
        XCTAssertEqual(actual, expected)
    }

    func testPairingSecretRejectsInvalidCodeLengthAndCharacters() {
        XCTAssertThrowsError(try AndroidTVLegacyMessages.secretDigest(
            pin: "123", clientModulus: [1], serverModulus: [2]
        ))
        XCTAssertThrowsError(try AndroidTVLegacyMessages.secretDigest(
            pin: "12G4", clientModulus: [1], serverModulus: [2]
        ))
    }

    func testJSONMessageStreamHandlesFragmentedAndCoalescedFrames() throws {
        let first = try AndroidTVLegacyMessages.pairingRequest(clientName: "First")
        let second = try AndroidTVLegacyMessages.pairingRequest(clientName: "Second")
        let stream = LegacyV1JSONMessageStream()

        XCTAssertTrue(stream.append(first.prefix(2)).isEmpty)
        XCTAssertTrue(stream.append(first.dropFirst(2).prefix(5)).isEmpty)
        var tail = Data(first.dropFirst(7))
        tail.append(second)
        let frames = stream.append(tail)

        XCTAssertEqual(frames.count, 2)
        let firstObject = try XCTUnwrap(JSONSerialization.jsonObject(with: frames[0]) as? [String: Any])
        let secondObject = try XCTUnwrap(JSONSerialization.jsonObject(with: frames[1]) as? [String: Any])
        XCTAssertEqual((firstObject["payload"] as? [String: String])?["client_name"], "First")
        XCTAssertEqual((secondObject["payload"] as? [String: String])?["client_name"], "Second")
    }

    func testCommandMessageStreamHandlesFragmentedFrames() {
        let stream = LegacyV1CommandMessageStream()
        let frame = AndroidTVLegacyMessages.key(code: 23, down: true)

        XCTAssertTrue(stream.append(frame.prefix(3)).isEmpty)
        let frames = stream.append(frame.dropFirst(3))
        XCTAssertEqual(frames, [frame])
    }
}
