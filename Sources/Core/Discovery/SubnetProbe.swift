import Foundation
import Network

final class SubnetProbe: @unchecked Sendable {
    static let portKinds: [(port: Int, kind: DriverKind)] = [
        (6466, .androidTV2),
        (3000, .webOS),
        (8001, .tizen)
    ]

    func scan(timeout: TimeInterval) async -> [TVDevice] {
        guard let prefix = Self.localSubnetPrefix() else {
            tvLog("Subnet probe skipped: no local IPv4 address", subsystem: "probe")
            return []
        }
        let startedAt = Date()
        let hosts = (1...254).map { "\(prefix).\($0)" }
        var devices: [TVDevice] = []
        let batchSize = 32
        for batchStart in stride(from: 0, to: hosts.count, by: batchSize) {
            if Date().timeIntervalSince(startedAt) > timeout { break }
            let batch = Array(hosts[batchStart..<min(batchStart + batchSize, hosts.count)])
            let batchDevices = await withTaskGroup(of: TVDevice?.self) { group in
                for host in batch {
                    group.addTask {
                        for candidate in Self.portKinds {
                            if await Self.probe(host: host, port: candidate.port, timeout: 0.6) {
                                return TVDevice(name: "TV \(host)",
                                                host: host,
                                                port: candidate.port,
                                                kind: candidate.kind,
                                                source: "scan")
                            }
                        }
                        return nil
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
        tvLog("Subnet probe finished: \(devices.count) candidates", subsystem: "probe")
        return devices
    }

    private static func probe(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        guard let portValue = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: portValue, using: .tcp)
            let stateLock = NSLock()
            var finished = false
            func finish(_ result: Bool) {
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
            connection.start(queue: DispatchQueue(label: "tvremote.probe"))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    static func localSubnetPrefix() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        var candidates: [String] = []
        while let current = ptr {
            let iface = current.pointee
            if let sockaddrPointer = iface.ifa_addr,
               sockaddrPointer.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: iface.ifa_name)
                if name == "en0" {
                    var address = sockaddr_in()
                    memcpy(&address, sockaddrPointer, MemoryLayout<sockaddr_in>.size)
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    inet_ntop(AF_INET, &address.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN))
                    let ip = String(cString: buffer)
                    if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                        candidates.append(ip)
                    }
                }
            }
            ptr = iface.ifa_next
        }
        guard let ip = candidates.first else { return nil }
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return parts[0..<3].joined(separator: ".")
    }
}
