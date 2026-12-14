import Foundation

@MainActor
final class DiscoveryService: ObservableObject {
    @Published var isScanning = false
    @Published var foundDevices: [TVDevice] = []

    private let mdns = MDNSBrowser()
    private let ssdp = SSDPScanner()
    private let probe = SubnetProbe()

    func scan() async {
        isScanning = true
        foundDevices = []
        tvLog("Discovery started", subsystem: "discovery")

        async let mdnsHits = mdns.scan(timeout: 6)
        async let ssdpHits = ssdp.scan(timeout: 6)
        async let probeHits = probe.scan(timeout: 9)
        let (mdnsResults, ssdpResults, probeResults) = await (mdnsHits, ssdpHits, probeHits)

        var descriptions: [String: UPnPDescriptionParser] = [:]
        for hit in ssdpResults {
            descriptions[hit.location] = await fetchDescription(hit.location)
        }

        var devices: [TVDevice] = []
        for (location, description) in descriptions {
            if let device = classifySSDP(hit: nil, location: location, description: description) {
                devices.append(device)
            }
        }

        for hit in mdnsResults {
            let host = normalizedHost(hit.host)
            guard !host.isEmpty else { continue }
            if let existing = devices.firstIndex(where: { $0.host == host }) {
                if devices[existing].name.isEmpty || devices[existing].name == host {
                    devices[existing].name = hit.name
                }
                continue
            }
            if let device = classifyMDNS(hit: hit, ssdpDescriptions: descriptions) {
                devices.append(device)
            }
        }

        for device in probeResults {
            if !devices.contains(where: { $0.host == device.host }) {
                devices.append(device)
            }
        }

        let unique = Self.deduplicate(devices)
        foundDevices = unique
        isScanning = false
        tvLog("Discovery finished: \(unique.count) devices", subsystem: "discovery")
    }

    private func fetchDescription(_ location: String) async -> UPnPDescriptionParser? {
        guard let url = URL(string: location) else { return nil }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let parser = UPnPDescriptionParser()
            parser.parse(data)
            return parser
        } catch {
            return nil
        }
    }

    private func classifySSDP(hit: SSDPHit?, location: String, description: UPnPDescriptionParser) -> TVDevice? {
        guard let url = URL(string: location),
              let host = url.host else { return nil }
        let manufacturer = description.manufacturer.lowercased()
        let name = description.friendlyName.isEmpty ? host : description.friendlyName

        if manufacturer.contains("lg") {
            return TVDevice(name: name, brand: "LG", model: description.modelName,
                            host: host, port: 3000, kind: .webOS, source: "SSDP")
        }
        if manufacturer.contains("samsung") {
            return TVDevice(name: name, brand: "Samsung", model: description.modelName,
                            host: host, port: 8001, kind: .tizen, source: "SSDP")
        }
        if manufacturer.contains("google") || manufacturer.contains("chromecast") {
            return TVDevice(name: name, brand: "Google", model: description.modelName,
                            host: host, port: 6466, kind: .androidTV2, source: "SSDP")
        }
        if manufacturer.contains("sony") || manufacturer.contains("philips")
            || manufacturer.contains("tcl") || manufacturer.contains("thomson")
            || manufacturer.contains("xiaomi") || manufacturer.contains("android")
            || manufacturer.contains("toshiba") || manufacturer.contains("hisense") {
            return TVDevice(name: name, brand: description.manufacturer, model: description.modelName,
                            host: host, port: 6466, kind: .androidTV2, source: "SSDP")
        }
        if description.renderingControlControlURL != nil || description.avTransportControlURL != nil {
            let port = url.port ?? 49152
            return TVDevice(name: name, brand: description.manufacturer, model: description.modelName,
                            host: host, port: port, kind: .dlna, source: "SSDP",
                            descriptionURL: location)
        }
        return nil
    }

    private func classifyMDNS(hit: MDNSHit,
                              ssdpDescriptions: [String: UPnPDescriptionParser]) -> TVDevice? {
        let host = normalizedHost(hit.host)
        switch hit.serviceType {
        case "_androidtvremote2._tcp":
            return TVDevice(name: hit.name, brand: "Android", host: host, port: 6466,
                            kind: .androidTV2, source: "mDNS")
        case "_androidtvremote._tcp":
            return TVDevice(name: hit.name, brand: "Android", host: host, port: 6466,
                            kind: .androidTVLegacy, source: "mDNS")
        case "_lge-remote-control._tcp":
            return TVDevice(name: hit.name, brand: "LG", host: host, port: 3000,
                            kind: .webOS, source: "mDNS")
        case "_googlecast._tcp":
            return TVDevice(name: hit.name, brand: "Google", host: host, port: 6466,
                            kind: .androidTV2, source: "mDNS")
        default:
            for (location, description) in ssdpDescriptions {
                guard let url = URL(string: location), url.host == host else { continue }
                if let device = classifySSDP(hit: nil, location: location, description: description) {
                    return TVDevice(name: hit.name, brand: device.brand, model: device.model,
                                    host: host, port: device.port, kind: device.kind, source: "mDNS+SSDP")
                }
            }
            return nil
        }
    }

    private func normalizedHost(_ host: String) -> String {
        var result = host
        if let percent = result.firstIndex(of: "%") {
            result = String(result[..<percent])
        }
        return result
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .replacingOccurrences(of: "..", with: ".")
    }

    static func deduplicate(_ devices: [TVDevice]) -> [TVDevice] {
        var byHost: [String: TVDevice] = [:]
        for device in devices {
            if let existing = byHost[device.host] {
                let preferred = preferredKind(existing.kind, device.kind)
                byHost[device.host] = TVDevice(id: existing.id, name: existing.name,
                                               brand: existing.brand, model: existing.model,
                                               host: existing.host,
                                               port: preferred.defaultPort,
                                               kind: preferred, source: existing.source)
            } else {
                byHost[device.host] = device
            }
        }
        return Array(byHost.values).sorted { $0.name < $1.name }
    }

    private static func preferredKind(_ a: DriverKind, _ b: DriverKind) -> DriverKind {
        let priority: [DriverKind: Int] = [.androidTV2: 4, .webOS: 4, .tizen: 4, .androidTVLegacy: 2, .dlna: 1]
        return (priority[a] ?? 0) >= (priority[b] ?? 0) ? a : b
    }
}
