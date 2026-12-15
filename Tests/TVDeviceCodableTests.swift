import XCTest
@testable import UniversalTVRemote

final class TVDeviceCodableTests: XCTestCase {
    func testCurrentDeviceRoundTrips() throws {
        let device = TVDevice(
            id: "androidTV2|192.168.1.20|6466",
            name: "Living room",
            brand: "Google",
            model: "Chromecast",
            host: "192.168.1.20",
            port: 6466,
            kind: .androidTV2,
            source: "ssdp")

        let decoded = try JSONDecoder().decode(TVDevice.self, from: JSONEncoder().encode(device))
        XCTAssertEqual(decoded, device)
    }

    func testOlderSavedDeviceWithoutOptionalMetadataStillDecodes() throws {
        let json = """
        {
          "id": "webOS|192.168.1.30|3000",
          "name": "LG TV",
          "host": "192.168.1.30",
          "port": 3000,
          "kind": "webOS"
        }
        """.data(using: .utf8)!

        let device = try JSONDecoder().decode(TVDevice.self, from: json)
        XCTAssertEqual(device.name, "LG TV")
        XCTAssertEqual(device.brand, "")
        XCTAssertEqual(device.model, "")
        XCTAssertEqual(device.source, "")
        XCTAssertEqual(device.host, "192.168.1.30")
    }
}