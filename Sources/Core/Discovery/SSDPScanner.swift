import Foundation
import Network

struct SSDPHit: Identifiable {
    var id: String { location }
    var location: String
    var serviceType: String
    var server: String
    var usn: String
}

final class SSDPScanner: @unchecked Sendable {
    private let multicastAddress = "239.255.255.250"
    private let multicastPort: UInt16 = 1900

    func scan(timeout: TimeInterval) async -> [SSDPHit] {
        let connection = NWConnection(host: NWEndpoint.Host(multicastAddress),
                                      port: NWEndpoint.Port(rawValue: multicastPort)!,
                                      using: .udp)
        let (stream, receivedContinuation) = AsyncStream<SSDPHit>.makeStream(bufferingPolicy: .bufferingOldest(16))

        await Self.waitReady(connection)

        let receiveLoop = Task {
            var seen = Set<URL>()
            while seen.count < 16 && !Task.isCancelled {
                let data = await receiveOne(connection)
                guard let data, !data.isEmpty else { break }
                guard let text = String(data: data, encoding: .utf8),
                      text.contains("200 OK") else { continue }
                if let hit = Self.parseResponse(text), let url = LocalTVHTTP.url(hit.location),
                   let host = url.host, SubnetProbe.isLocalIPv4Host(host),
                   seen.insert(url).inserted {
                    receivedContinuation.yield(hit)
                    tvLog("SSDP hit at \(host)", subsystem: "discovery")
                }
            }
            receivedContinuation.finish()
        }

        let search = Self.mSearchRequest()
        for _ in 0..<3 {
            connection.send(content: search, completion: .contentProcessed { _ in })
            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        let deadlineTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            receivedContinuation.finish()
        }
        var result: [SSDPHit] = []
        for await hit in stream {
            result.append(hit)
        }
        deadlineTask.cancel()
        receiveLoop.cancel()
        receivedContinuation.finish()
        connection.cancel()
        return result
    }

    private static func waitReady(_ connection: NWConnection) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let lock = NSLock()
            var finished = false

            func finish() {
                lock.lock()
                let shouldResume = !finished
                finished = true
                lock.unlock()
                if shouldResume { continuation.resume() }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed, .cancelled:
                    finish()
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "tvremote.ssdp"))

            // Network.framework is expected to publish a terminal/ready state,
            // but never let multicast setup suspend discovery indefinitely.
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                finish()
            }
        }
    }

    private func receiveOne(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            connection.receiveMessage { data, _, _, error in
                if error != nil {
                    cont.resume(returning: nil)
                } else {
                    cont.resume(returning: data)
                }
            }
        }
    }

    static func mSearchRequest() -> Data {
        let text = """
        M-SEARCH * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        MAN: "ssdp:discover"\r
        MX: 3\r
        ST: ssdp:all\r
        \r

        """
        return Data(text.utf8)
    }

    static func parseResponse(_ text: String) -> SSDPHit? {
        var location: String?
        var serviceType: String?
        var server: String?
        var usn: String?
        for line in text.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "location": location = value
            case "st", "nt": serviceType = value
            case "server": server = value
            case "usn": usn = value
            default: break
            }
        }
        guard let location, let serviceType else { return nil }
        return SSDPHit(location: location, serviceType: serviceType,
                       server: server ?? "", usn: usn ?? "")
    }
}
