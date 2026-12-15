import XCTest
@testable import UniversalTVRemote

final class AnymoteMessageStreamTests: XCTestCase {
    func testFragmentedHeaderAndPayloadAreBuffered() {
        let stream = AnymoteMessageStream()
        let frame = AnymoteCodec.encode(type: .pairingString, payload: Data("1234".utf8))

        XCTAssertTrue(stream.append(frame.prefix(2)).isEmpty)
        XCTAssertTrue(stream.append(frame.dropFirst(2).prefix(4)).isEmpty)

        let messages = stream.append(frame.suffix(frame.count - 6))
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].type.rawValue, AnymoteMessage.MessageType.pairingString.rawValue)
        XCTAssertEqual(String(data: Data(messages[0].payload), encoding: .utf8), "1234")
    }

    func testMultipleMessagesInOneChunkPreserveOrder() {
        let stream = AnymoteMessageStream()
        var data = AnymoteCodec.encode(type: .pairingString, payload: Data("first".utf8))
        data.append(AnymoteCodec.encode(type: .pairingAcceptance, payload: Data("ok".utf8)))

        let messages = stream.append(data)

        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.map { $0.type.rawValue }, [
            AnymoteMessage.MessageType.pairingString.rawValue,
            AnymoteMessage.MessageType.pairingAcceptance.rawValue
        ])
    }

    func testResetDropsPartialMessage() {
        let stream = AnymoteMessageStream()
        let frame = AnymoteCodec.encode(type: .pairingString, payload: Data("payload".utf8))

        XCTAssertTrue(stream.append(frame.prefix(4)).isEmpty)
        stream.reset()

        XCTAssertTrue(stream.append(frame.suffix(frame.count - 4)).isEmpty)
    }

    func testOversizedFrameIsRejectedAndStreamCanRecover() {
        let stream = AnymoteMessageStream()
        XCTAssertTrue(stream.append(Data([1, 0, 0x0F, 0x42, 0x41])).isEmpty)

        let valid = AnymoteCodec.encode(type: .pairingAcceptance, payload: Data("ok".utf8))
        let messages = stream.append(valid)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].type.rawValue, AnymoteMessage.MessageType.pairingAcceptance.rawValue)
    }
}
