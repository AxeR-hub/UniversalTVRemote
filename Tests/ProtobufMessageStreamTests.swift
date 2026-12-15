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

    func testMalformedCompleteFrameIsSkippedAndNextFrameIsDelivered() {
        let stream = ProtobufMessageStream()
        var received: [[UInt8]] = []
        stream.onMessage = { received.append($0) }

        stream.append(Data([
            0x00, 0x00, 0x00, 0x01, 0x00, // invalid protobuf tag: field zero
            0x00, 0x00, 0x00, 0x02, 0x08, 0x01
        ]))

        XCTAssertEqual(received, [[0x08, 0x01]])
    }

    func testInvalidFrameLengthResetsBufferAndAllowsNextConnectionData() {
        let stream = ProtobufMessageStream()
        var received: [[UInt8]] = []
        stream.onMessage = { received.append($0) }

        // 1,000,001 bytes exceeds the configured one-megabyte frame limit.
        stream.append(Data([0x00, 0x0F, 0x42, 0x41]))
        stream.append(Data([0x00, 0x00, 0x00, 0x02, 0x08, 0x01]))

        XCTAssertEqual(received, [[0x08, 0x01]])
    }

    func testResetClearsMessagesBufferedBeforeHandlerRegistration() {
        let stream = ProtobufMessageStream()
        stream.append(Data([0x00, 0x00, 0x00, 0x02, 0x08, 0x01]))
        stream.reset()

        var received: [[UInt8]] = []
        stream.onMessage = { received.append($0) }

        XCTAssertTrue(received.isEmpty)
    }
}
