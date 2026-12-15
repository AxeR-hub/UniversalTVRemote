import Foundation

final class DLNADriver: TVDeviceDriver, @unchecked Sendable {
    let device: TVDevice
    private var credentials: DriverCredentials
    var credentialsSink: ((DriverCredentials) -> Void)?

    private var avTransportURL: URL?
    private var renderingControlURL: URL?
    private(set) var state: ConnectionState = .idle
    private var stateContinuation: AsyncStream<ConnectionState>.Continuation?
    let stateStream: AsyncStream<ConnectionState>

    var capabilities: Set<DriverCapability> {
        var caps: Set<DriverCapability> = []
        if avTransportURL != nil {
            caps.insert(.playback)
        }
        if renderingControlURL != nil {
            caps.insert(.volume)
            caps.insert(.absoluteVolume)
        }
        return caps
    }

    init(device: TVDevice, credentials: DriverCredentials) {
        self.device = device
        self.credentials = credentials
        var continuation: AsyncStream<ConnectionState>.Continuation?
        stateStream = AsyncStream { continuation = $0 }
        self.stateContinuation = continuation
    }

    private func emit(_ newState: ConnectionState) {
        state = newState
        stateContinuation?.yield(newState)
    }

    func connect() async throws {
        emit(.connecting)
        let descriptionURL = credentials.extra["descriptionURL"]
            ?? device.descriptionURL
            ?? "http://\(device.host):\(device.port)/description.xml"
        guard let url = URL(string: descriptionURL) else {
            throw DriverError.connectionFailed("Некорректный URL описания устройства")
        }
        var descriptionRequest = URLRequest(url: url)
        descriptionRequest.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: descriptionRequest)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DriverError.connectionFailed("Не удалось прочитать описание UPnP")
        }
        let parser = UPnPDescriptionParser()
        parser.parse(Data(data))
        let base = Self.baseURL(from: url)
        avTransportURL = Self.resolve(parser.avTransportControlURL, base: base)
        renderingControlURL = Self.resolve(parser.renderingControlControlURL, base: base)
        guard avTransportURL != nil || renderingControlURL != nil else {
            throw DriverError.badResponse("В устройстве нет AVTransport/RenderingControl")
        }
        emit(.connected)
    }

    static func baseURL(from url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, let host = components.host else {
            return ""
        }
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    static func resolve(_ path: String?, base: String) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http") {
            return URL(string: path)
        }
        guard let baseURL = URL(string: base) else { return nil }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL
    }

    func disconnect() async {
        emit(.disconnected)
    }

    func press(_ key: RemoteKey) async throws {
        guard let avTransportURL else { throw DriverError.unsupported("управление воспроизведением") }
        switch key {
        case .playPause:
            let response = try await soap(
                action: "GetTransportInfo",
                service: "AVTransport",
                url: avTransportURL,
                body: "<InstanceID>0</InstanceID>"
            )
            guard let transportState = Self.xmlValue("CurrentTransportState", in: response) else {
                throw DriverError.badResponse("Не удалось определить состояние DLNA-плеера")
            }
            if transportState == "PLAYING" {
                try await soap(action: "Pause", service: "AVTransport", url: avTransportURL,
                               body: "<InstanceID>0</InstanceID>")
            } else {
                try await soap(action: "Play", service: "AVTransport", url: avTransportURL,
                               body: "<InstanceID>0</InstanceID><Speed>1</Speed>")
            }
        case .stop:
            try await soap(action: "Stop", service: "AVTransport", url: avTransportURL,
                           body: "<InstanceID>0</InstanceID>")
        case .rewind:
            try await seek(relative: "-00:00:15")
        case .fastForward:
            try await seek(relative: "+00:00:15")
        default:
            throw DriverError.unsupported("кнопка \(key.label)")
        }
    }

    private func seek(relative: String) async throws {
        guard let avTransportURL else { throw DriverError.unsupported("перемотка") }
        try await soap(action: "Seek", service: "AVTransport", url: avTransportURL, body: """
        <InstanceID>0</InstanceID><Unit>REL_TIME</Unit><Target>\(relative)</Target>
        """)
    }

    func play(uri: String) async throws {
        guard let avTransportURL else { throw DriverError.unsupported("воспроизведение") }
        try await soap(action: "SetAVTransportURI", service: "AVTransport", url: avTransportURL, body: """
        <InstanceID>0</InstanceID><CurrentURI>\(uri.xmlEscaped)</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>
        """)
        try await soap(action: "Play", service: "AVTransport", url: avTransportURL,
                       body: "<InstanceID>0</InstanceID><Speed>1</Speed>")
    }

    func setVolume(percent: Int) async throws {
        guard let renderingControlURL else { throw DriverError.unsupported("громкость") }
        try await soap(action: "SetVolume", service: "RenderingControl", url: renderingControlURL, body: """
        <InstanceID>0</InstanceID><Channel>Master</Channel><DesiredVolume>\(percent)</DesiredVolume>
        """)
    }

    func setMute(_ enabled: Bool) async throws {
        guard let renderingControlURL else { throw DriverError.unsupported("звук") }
        try await soap(action: "SetMute", service: "RenderingControl", url: renderingControlURL, body: """
        <InstanceID>0</InstanceID><Channel>Master</Channel><DesiredMute>\(enabled ? 1 : 0)</DesiredMute>
        """)
    }

    func powerToggle() async throws {
        throw DriverError.unsupported("питание")
    }

    func launchApp(_ shortcut: AppShortcut) async throws {
        throw DriverError.unsupported("запуск приложений")
    }

    @discardableResult
    private func soap(action: String, service: String, url: URL, body: String) async throws -> Data {
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:\(action) xmlns:u="urn:schemas-upnp-org:service:\(service):1">
              \(body)
            </u:\(action)>
          </s:Body>
        </s:Envelope>
        """
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("urn:schemas-upnp-org:service:\(service):1#\(action)",
                         forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(envelope.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DriverError.connectionFailed("Нет ответа")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw DriverError.badResponse("SOAP \(action): HTTP \(http.statusCode)")
        }
        return data
    }

    private static func xmlValue(_ element: String, in data: Data) -> String? {
        guard let xml = String(data: data, encoding: .utf8) else { return nil }
        let opening = "<\(element)>"
        let closing = "</\(element)>"
        guard let start = xml.range(of: opening),
              let end = xml.range(of: closing, range: start.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[start.upperBound..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension String {
    var xmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

final class UPnPDescriptionParser: NSObject, XMLParserDelegate {
    private(set) var friendlyName = ""
    private(set) var manufacturer = ""
    private(set) var modelName = ""
    private(set) var avTransportControlURL: String?
    private(set) var renderingControlControlURL: String?

    private var currentElement = ""
    private var currentText = ""
    private var currentServiceType = ""
    private var currentControlURL: String?

    func parse(_ data: Data) {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        currentElement = elementName
        currentText = ""
        if elementName == "service" {
            currentServiceType = ""
            currentControlURL = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "friendlyName": friendlyName = text
        case "manufacturer": manufacturer = text
        case "modelName": modelName = text
        case "serviceType": currentServiceType = text
        case "controlURL": currentControlURL = text
        case "service":
            if currentServiceType.contains("AVTransport:1") {
                avTransportControlURL = currentControlURL
            }
            if currentServiceType.contains("RenderingControl:1") {
                renderingControlControlURL = currentControlURL
            }
        default:
            break
        }
    }
}
