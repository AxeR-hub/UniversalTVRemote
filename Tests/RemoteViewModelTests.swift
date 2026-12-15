import XCTest
@testable import UniversalTVRemote

final class RemoteViewModelTests: XCTestCase {
    @MainActor
    func testReconnectsWhenDriverStateIsNoLongerUsable() {
        XCTAssertTrue(RemoteViewModel.shouldReconnect(
            after: DriverError.badResponse("temporary transport failure"),
            connectionState: .disconnected
        ))
        XCTAssertTrue(RemoteViewModel.shouldReconnect(
            after: DriverError.badResponse("temporary transport failure"),
            connectionState: .failed("socket closed")
        ))
    }

    @MainActor
    func testRecognizesTransportErrorsWithEnglishAndRussianDescriptions() {
        for message in [
            "The network connection was lost",
            "WebSocket closed",
            "Connection timed out",
            "Нет соединения",
            "Сокет закрыт"
        ] {
            XCTAssertTrue(
                RemoteViewModel.shouldReconnect(
                    after: DriverError.badResponse(message),
                    connectionState: .connected
                ),
                "Expected transport error to trigger recovery: \(message)"
            )
        }
    }

    @MainActor
    func testDoesNotReconnectForUnsupportedFeatureWhileConnected() {
        XCTAssertFalse(RemoteViewModel.shouldReconnect(
            after: DriverError.unsupported("точная громкость"),
            connectionState: .connected
        ))
    }
}
