import Foundation
import Network

final class SubnetProbe: @unchecked Sendable {
    static let portKinds: [(port: Int, kind: DriverKind)] = [
        (6466, .androidTV2),
        (6467, .androidTV2),
        (3001, .webOS),
        (8002, .tizen)
    ]

    func scan(timeout: TimeInterval) async -> [TVDevice] {
        guard let hosts = Self.localIPv4Hosts() else {
            tvLog("Subnet probe skipped: no usable local IPv4 network", subsystem: "probe")
            return []
        }

        let startedAt = Date()
        var devices: [TVDevice] = []
        let batchSize = 24

        for batchStart in stride(from: 0, to: hosts.count, by: batchSize) {
            if Date().timeIntervalSince(startedAt) >= timeout { break }
            let batch = Array(hosts[batchStart..<min(batchStart + batchSize, hosts.count)])
            let batchDevices = await withTaskGroup(of: TVDevice?.self) { group in
                for host in batch {
                    group.addTask {
                        let openPorts = await withTaskGroup(of: (Int, DriverKind, Bool).self) { portGroup in
                            for candidate in Self.portKinds {
                                portGroup.addTask {
                                    let isOpen = await Self.probe(
                                        host: host, port: candidate.port, timeout: 0.55)
                                    return (candidate.port, candidate.kind, isOpen)
                                }
                            }
                            var results: [(Int, DriverKind, Bool)] = []
                            for await result in portGroup { results.append(result) }
                            return results
                        }

                        guard let selected = Self.portKinds.first(where: { candidate in
                            openPorts.contains { $0.0 == candidate.port && $0.2 }
                        }) else { return nil }

                        // Android TV uses 6467 for pairing and 6466 for the remote session.
                        let reportedPort = selected.kind == .androidTV2 ? 6466 : selected.port
                        return TVDevice(name: "TV \(host)",
                                        host: host,
                                        port: reportedPort,
                                        kind: selected.kind,
                                        source: "scan")
                    }
                }
                var found: [TVDevice] = []
                for await device in group {
                    if let device { found.append(device) }
                }
                return found
            }
            devices.append(contentsOf: batchDevices)
        }

        tvLog("Subnet probe finished: \(devices.count) candidates across \(hosts.count) hosts",
              subsystem: "probe")
        return devices
    }

    private static func probe(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        guard let portValue = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: portValue, using: .tcp)
            let stateLock = NSLock()
            var finished = false

            @Sendable func finish(_ result: Bool) {
                stateLock.lock()
                let shouldResume = !finished
                finished = true
                stateLock.unlock()
                guard shouldResume else { return }
                connection.cancel()
                cont.resume(returning: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "tvremote.probe.\(host).\(port)"))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish(false)
            }
        }
    }

    /// Builds a bounded host list from the actual IPv4 address and netmask on Wi-Fi.
    /// Networks larger than /22 are sampled around the device address to avoid a
    /// potentially tens-of-thousands-host scan on mobile networks.
    static func localIPv4Hosts() -> [String]? {
        guard let (ip, mask) = localIPv4Network() else { return nil }
        let network = ip & mask
        let broadcast = network | ~mask
        let firstHost = network &+ 1
        let lastHost = broadcast &- 1
        guard firstHost <= lastHost else { return nil }

        let maximumHosts: UInt32 = 1022
        let count = lastHost - firstHost + 1
        let scanFirst: UInt32
        let scanLast: UInt32
        if count > maximumHosts {
            let half = maximumHosts / 2
            scanFirst = max(firstHost, ip > half ? ip - half : firstHost)
            scanLast = min(lastHost, scanFirst + maximumHosts - 1)
        } else {
            scanFirst = firstHost
            scanLast = lastHost
        }

        return (scanFirst...scanLast).map { ipv4String($0) }
    }

    static func isLocalIPv4Host(_ host: String) -> Bool {
        guard let address = IPv4Address(host), let (ip, mask) = localIPv4Network() else { return false }
        let candidate = address.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let network = ip & mask
        return candidate & mask == network && candidate != ip
            && candidate != network && candidate != (network | ~mask)
    }

    private static func localIPv4Network() -> (UInt32, UInt32)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            // Advance before any guard/continue. A defer declared in this loop body
            // runs when the function scope exits, not at the end of each iteration.
            pointer = current.pointee.ifa_next
            let interface = current.pointee
            guard String(cString: interface.ifa_name) == "en0",
                  let addressPointer = interface.ifa_addr,
                  let maskPointer = interface.ifa_netmask,
                  addressPointer.pointee.sa_family == UInt8(AF_INET),
                  maskPointer.pointee.sa_family == UInt8(AF_INET) else { continue }

            var address = sockaddr_in()
            var netmask = sockaddr_in()
            memcpy(&address, addressPointer, MemoryLayout<sockaddr_in>.size)
            memcpy(&netmask, maskPointer, MemoryLayout<sockaddr_in>.size)

            let ip = UInt32(bigEndian: address.sin_addr.s_addr)
            let mask = UInt32(bigEndian: netmask.sin_addr.s_addr)
            guard ip != 0, ip != 0x7F000001, mask != 0 else { continue }

            let prefixLength = mask.nonzeroBitCount
            let expectedMask: UInt32 = prefixLength == 0 ? 0 : (UInt32.max << (32 - prefixLength))
            guard mask == expectedMask, prefixLength <= 30 else { continue }

            return (ip, mask)
        }
        return nil
    }

    private static func ipv4String(_ hostOrderAddress: UInt32) -> String {
        var address = in_addr(s_addr: hostOrderAddress.bigEndian)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &address, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buffer)
    }

    /// Kept as a compatibility helper for callers that only need a /24 prefix.
    static func localSubnetPrefix() -> String? {
        guard let first = localIPv4Hosts()?.first else { return nil }
        let parts = first.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return parts[0..<3].joined(separator: ".")
    }
}
