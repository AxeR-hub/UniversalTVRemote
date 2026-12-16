import XCTest
@testable import UniversalTVRemote

final class AndroidTVTextSyncTests: XCTestCase {
    func testFastTypingIsCoalescedWhileWaitingForPreviousEdit() throws {
        var sync = AndroidTVTextSync(text: "")
        sync.edit("П", at: 1)
        sync.edit("Пр", at: 1.1)
        XCTAssertNil(sync.nextUpdate(at: 1.3))
        XCTAssertEqual(try XCTUnwrap(sync.nextUpdate(at: 1.4)).target, "Пр")
        sync.didSend("Пр", at: 1.4)

        sync.edit("Привет", at: 1.5)
        sync.receive("П", at: 1.6)
        XCTAssertNil(sync.nextUpdate(at: 1.8))
        sync.receive("Пр", at: 1.9)
        let update = try XCTUnwrap(sync.nextUpdate(at: 1.9))
        XCTAssertEqual(update.previous, "Пр")
        XCTAssertEqual(update.target, "Привет")
    }

    func testSettledPartialReportCanRecoverMissingSuffix() throws {
        var sync = AndroidTVTextSync(text: "")
        sync.edit("Привет", at: 1)
        sync.didSend("Привет", at: 1.3)
        sync.receive("Пр", at: 1.45)
        sync.receive("Пр", at: 1.9)

        let update = try XCTUnwrap(sync.nextUpdate(at: 1.9))
        XCTAssertEqual(update.previous, "Пр")
        XCTAssertEqual(update.target, "Привет")
    }

    func testMissingEchoDoesNotReplayAnAlreadySentEdit() {
        var sync = AndroidTVTextSync(text: "")
        sync.edit("Привет", at: 1)
        sync.didSend("Привет", at: 1.3)
        sync.receive("", at: 2)
        XCTAssertNil(sync.nextUpdate(at: 2))
    }
}
