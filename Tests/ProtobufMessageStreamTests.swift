import XCTest
@testable import UniversalTVRemote

final class ProtobufMessageStreamTests: XCTestCase {
    func testFragmentedFrameIsDeliveredAfterCompletePayloadArrives() {
        let stream = ProtobufMessageStream()
        var received: [[UInt8]] = []
        stream.onMessage = { received.append($0) }

        stream.append(Data([0x00, 0x00]))
        XCTAssertTrue(received.isEmpty)

        stream.append(Data([0x00, 0x02, 0x08]))
        XCTAssertTrue(received.isEmpty)

        stream.append(Data([0x01]))
        XCTAssertEqual(received, [[0x08, 0x01]])
    }

    func testMessageArrivingBeforeHandlerRegistrationIsBuffered() {
        let stream = ProtobufMessageStream()
        stream.append(Data([0x00, 0x00, 0x00, 0x02, 0x08, 0x01]))

        var received: [[UInt8]] = []
        stream.onMessage = { received.append($0) }

        XCTAssertEqual(received, [[0x08, 0x01]])
    }

    func testMultipleFramesInOneTCPChunkAreDeliveredInOrder() {
        let stream = ProtobufMessageStream()
        var received: [[UInt8]] = []
        stream.onMessage = { received.append($0) }

        stream.append(Data([
            0x00, 0x00, 0x00, 0x02, 0x08, 0x01,
            0x00, 0x00, 0x00, 0x02, 0x08, 0x02
        ]))

        XCTAssertEqual(received, [[0x08, 0x01], [0x08, 0x02]])
    }
}
