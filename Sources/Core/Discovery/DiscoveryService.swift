import Foundation

@MainActor
final class DiscoveryService: ObservableObject {
    @Published var isScanning = false
    @Published var foundDevices: [TVDevice] = []

    private let mdns = MDNSBrowser()
    private let ssdp = SSDPScanner()
    private let probe = SubnetProbe()

    func scan() async {
        // A second scan would reset the shared mDNS browser while the first scan
        // is still collecting results. Keep the discovery pipeline single-flight.
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        foundDevices = []
        tvLog("Discovery started", subsystem: "discovery")

        async let mdnsHits = mdns.scan(timeout: 6)
        async let ssdpHits = ssdp.scan(timeout: 6)
        async let probeHits = probe.scan(timeout: 9)
        let (mdnsResults, ssdpResults, probeResults) = await (mdnsHits, ssdpHits, probeHits)
        guard !Task.isCancelled else { return }

        let descriptions = await withTaskGroup(of: (String, UPnPDescriptionParser?).self) { group in
            for hit in ssdpResults {
                group.addTask {
                    let description = await Self.fetchDescription(hit.location)
                    return (hit.location, description)
                }
            }
            var descriptions: [String: UPnPDescriptionParser] = [:]
            for await (location, description) in group { descriptions[location] = description }
            return descriptions
        }
        guard !Task.isCancelled else { return }

        var devices: [TVDevice] = []
        for (location, description) in descriptions {
            if let device = Self.classifySSDP(location: location, description: description) {
                devices.append(device)
            }
        }

        for hit in mdnsResults {
            let host = Self.normalizedHost(hit.host)
            guard !host.isEmpty else { continue }
            // Keep each protocol discovery result until deduplication so an SSDP
            // DLNA record cannot hide a real Android TV / webOS / Tizen endpoint.
            if let device = classifyMDNS(hit: hit, ssdpDescriptions: descriptions) {
                devices.append(device)
            }
        }

        // Do not discard a subnet-probe result just because SSDP found another
        // service on the same host. A television can expose DLNA and a separate
        // remote-control protocol; deduplicate() chooses the best driver later.
        devices.append(contentsOf: probeResults)

        let unique = Self.deduplicate(devices)
        foundDevices = unique
        tvLog("Discovery finished: \(unique.count) devices", subsystem: "discovery")
    }

    private nonisolated static func fetchDescription(_ location: String) async -> UPnPDescriptionParser? {
        guard let url = LocalTVHTTP.url(location) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        do {
            let (data, http) = try await LocalTVHTTP.data(for: request, maximumBytes: 262_144)
            guard (200..<300).contains(http.statusCode) else { return nil }
            let parser = UPnPDescriptionParser()
            return parser.parse(data) ? parser : nil
        } catch {
            return nil
        }
    }

    static func classifySSDP(location: String, description: UPnPDescriptionParser) -> TVDevice? {
        guard let url = URL(string: location),
              let rawHost = url.host else { return nil }
        let host = normalizedHost(rawHost)
        let name = description.friendlyName.isEmpty ? host : description.friendlyName

        // UPnP manufacturer metadata identifies the vendor, not the remote
        // control protocol. A DLNA advertisement must never be treated as proof
        // that webOS or Tizen control ports are available. Those drivers are
        // discovered through their own mDNS services or open protocol ports.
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
        let host = Self.normalizedHost(hit.host)
        switch hit.serviceType {
        case "_androidtvremote2._tcp":
            return TVDevice(name: hit.name, brand: "Android", host: host, port: hit.port > 0 ? hit.port : 6466,
                            kind: .androidTV2, source: "mDNS")
        case "_androidtvremote._tcp":
            return TVDevice(name: hit.name, brand: "Android", host: host, port: hit.port > 0 ? hit.port : 6466,
                            kind: .androidTVLegacy, source: "mDNS")
        case "_lge-remote-control._tcp":
            return TVDevice(name: hit.name, brand: "LG", host: host, port: hit.port > 0 ? hit.port : 3000,
                            kind: .webOS, source: "mDNS")
        case "_googlecast._tcp":
            // Google Cast is a different protocol from Android TV Remote v2.
            // Do not advertise it as a controllable Android TV remote endpoint.
            return nil
        default:
            for (location, description) in ssdpDescriptions {
                guard let url = URL(string: location), let rawHost = url.host, Self.normalizedHost(rawHost) == host else { continue }
                if let device = Self.classifySSDP(location: location, description: description) {
                    return TVDevice(name: hit.name, brand: device.brand, model: device.model,
                                    host: host, port: device.port, kind: device.kind, source: "mDNS+SSDP",
                                    descriptionURL: device.descriptionURL)
                }
            }
            return nil
        }
    }

    static func normalizedHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.count > 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        // Preserve IPv6 zone identifiers: link-local addresses need the
        // interface scope after '%' to remain routable.
        if !trimmed.contains(":") && !trimmed.contains("%") && trimmed.hasSuffix(".") {
            return String(trimmed.dropLast())
        }
        return trimmed
    }

    static func deduplicate(_ devices: [TVDevice]) -> [TVDevice] {
        var byHost: [String: TVDevice] = [:]
        for incoming in devices {
            guard let existing = byHost[incoming.host] else {
                byHost[incoming.host] = incoming
                continue
            }

            let existingPriority = priority(existing.kind)
            let incomingPriority = priority(incoming.kind)
            let useIncoming = incomingPriority > existingPriority
                || (incomingPriority == existingPriority
                    && existing.source == "scan" && incoming.source != "scan")
            var merged = useIncoming ? incoming : existing
            let secondary = useIncoming ? existing : incoming

            if merged.name.isEmpty || merged.name == merged.host {
                merged.name = secondary.name
            }
            if merged.brand.isEmpty { merged.brand = secondary.brand }
            if merged.model.isEmpty { merged.model = secondary.model }
            if merged.descriptionURL == nil {
                merged.descriptionURL = secondary.descriptionURL
            }
            if merged.port <= 0 { merged.port = secondary.port }
            let sources = Set((existing.source + "+" + incoming.source)
                .split(separator: "+").map(String.init).filter { !$0.isEmpty })
            merged.source = sources.sorted().joined(separator: "+")
            merged.id = "\(merged.kind.rawValue)|\(merged.host)|\(merged.port)"
            byHost[incoming.host] = merged
        }
        return Array(byHost.values).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func priority(_ kind: DriverKind) -> Int {
        switch kind {
        case .androidTV2, .webOS, .tizen: return 4
        case .androidTVLegacy: return 3
        case .dlna: return 1
        }
    }
}
