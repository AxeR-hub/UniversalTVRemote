import XCTest
@testable import UniversalTVRemote

final class DiscoveryServiceTests: XCTestCase {
    @MainActor
    func testHostNormalizationPreservesIPv6InterfaceScope() {
        XCTAssertEqual(DiscoveryService.normalizedHost("fe80::1234%en0"), "fe80::1234%en0")
    }

    @MainActor
    func testHostNormalizationRemovesIPv6URLBracketsOnly() {
        XCTAssertEqual(DiscoveryService.normalizedHost("[fe80::1234%en0]"), "fe80::1234%en0")
    }

    @MainActor
    func testHostNormalizationRemovesTrailingDNSRootDot() {
        XCTAssertEqual(DiscoveryService.normalizedHost("living-room-tv.local."), "living-room-tv.local")
    }

    @MainActor
    func testDeduplicationPreservesDLNADescriptionURLWhenRemoteDriverWins() {
        let dlna = TVDevice(
            name: "Living Room TV",
            brand: "Unknown",
            host: "192.168.1.40",
            port: 49152,
            kind: .dlna,
            source: "SSDP",
            descriptionURL: "http://192.168.1.40:1400/description.xml"
        )
        let remote = TVDevice(
            name: "Living Room TV",
            brand: "Android",
            host: "192.168.1.40",
            port: 6466,
            kind: .androidTV2,
            source: "mDNS"
        )

        let result = DiscoveryService.deduplicate([dlna, remote])

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].kind, .androidTV2)
        XCTAssertEqual(result[0].port, 6466)
        XCTAssertEqual(
            result[0].descriptionURL,
            "http://192.168.1.40:1400/description.xml"
        )
        XCTAssertTrue(result[0].source.contains("SSDP"))
        XCTAssertTrue(result[0].source.contains("mDNS"))
    }

    @MainActor
    func testSubnetProbeRemoteDriverOutranksDLNARecordFromSameHost() {
        let dlna = TVDevice(
            name: "Unknown Renderer",
            host: "192.168.1.60",
            port: 49200,
            kind: .dlna,
            source: "SSDP",
            descriptionURL: "http://192.168.1.60:1400/description.xml"
        )
        let probe = TVDevice(
            name: "TV 192.168.1.60",
            host: "192.168.1.60",
            port: 6466,
            kind: .androidTV2,
            source: "scan"
        )

        let result = DiscoveryService.deduplicate([dlna, probe])

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].kind, .androidTV2)
        XCTAssertEqual(result[0].port, 6466)
        XCTAssertEqual(
            result[0].descriptionURL,
            "http://192.168.1.60:1400/description.xml"
        )
        XCTAssertTrue(result[0].source.contains("scan"))
        XCTAssertTrue(result[0].source.contains("SSDP"))
    }

    @MainActor
    func testDeduplicationDoesNotReplaceDiscoveredDLNAPortWithDefaultPort() {
        let first = TVDevice(
            name: "Renderer",
            host: "192.168.1.50",
            port: 49200,
            kind: .dlna,
            source: "SSDP",
            descriptionURL: "http://192.168.1.50:1400/description.xml"
        )
        let duplicate = TVDevice(
            name: "Renderer",
            host: "192.168.1.50",
            port: 49152,
            kind: .dlna,
            source: "scan"
        )

        let result = DiscoveryService.deduplicate([first, duplicate])

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].port, 49200)
        XCTAssertEqual(
            result[0].descriptionURL,
            "http://192.168.1.50:1400/description.xml"
        )
    }

    func testSubnetProbeIncludesSecureAndPairingPorts() {
        let ports = Set(SubnetProbe.portKinds.map(\.port))

        XCTAssertEqual(ports, Set([6466, 6467, 3001, 8002]))
    }
    func testDLNAEndpointsStayOnDeviceHost() {
        let base = "http://192.168.1.40:1400/upnp/"
        XCTAssertNil(DLNADriver.resolve("http://192.168.1.41/control", base: base))
        XCTAssertNil(DLNADriver.resolve("//192.168.1.41/control", base: base))
        XCTAssertNil(DLNADriver.resolve("ftp://192.168.1.40/control", base: base))
        XCTAssertNil(LocalTVHTTP.url("http://tv.local/description.xml"))
        XCTAssertEqual(DLNADriver.resolve("/control", base: base)?.host, "192.168.1.40")
    }

    func testDLNAControlURLResolutionHandlesDescriptionDirectoryAndRootPaths() throws {
        let descriptionURL = try XCTUnwrap(
            URL(string: "http://192.168.1.40:1400/upnp/description.xml")
        )
        let base = DLNADriver.baseURL(from: descriptionURL)

        XCTAssertEqual(
            DLNADriver.resolve("control/AVTransport", base: base)?.absoluteString,
            "http://192.168.1.40:1400/upnp/control/AVTransport"
        )
        XCTAssertEqual(
            DLNADriver.resolve("/control/RenderingControl", base: base)?.absoluteString,
            "http://192.168.1.40:1400/control/RenderingControl"
        )
    }


    @MainActor
    func testLGAndSamsungDLNAMetadataDoesNotImplyTheirRemoteProtocols() throws {
        for manufacturer in ["LG Electronics", "Samsung Electronics"] {
            let xml = """
            <root><device>
              <friendlyName>Living Room TV</friendlyName>
              <manufacturer>\(manufacturer)</manufacturer>
              <modelName>Generic Smart TV</modelName>
              <serviceList>
                <service>
                  <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
                  <controlURL>/upnp/control/AVTransport</controlURL>
                </service>
              </serviceList>
            </device></root>
            """
            let parser = UPnPDescriptionParser()
            parser.parse(Data(xml.utf8))

            let device = try XCTUnwrap(
                DiscoveryService.classifySSDP(
                    location: "http://192.168.1.88:1400/description.xml",
                    description: parser
                )
            )

            XCTAssertEqual(device.kind, .dlna)
            XCTAssertEqual(device.port, 1400)
        }
    }

    @MainActor
    func testSonyDLNAMetadataDoesNotImplyAndroidRemoteProtocol() throws {
        let xml = """
        <root><device>
          <friendlyName>Sony Living Room</friendlyName>
          <manufacturer>Sony Corporation</manufacturer>
          <modelName>BRAVIA</modelName>
          <serviceList>
            <service>
              <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
              <controlURL>/upnp/control/AVTransport</controlURL>
            </service>
          </serviceList>
        </device></root>
        """
        let parser = UPnPDescriptionParser()
        parser.parse(Data(xml.utf8))

        let device = try XCTUnwrap(
            DiscoveryService.classifySSDP(
                location: "http://192.168.1.77:1400/description.xml",
                description: parser
            )
        )

        XCTAssertEqual(device.kind, .dlna)
        XCTAssertEqual(device.port, 1400)
        XCTAssertEqual(device.host, "192.168.1.77")
    }

}
