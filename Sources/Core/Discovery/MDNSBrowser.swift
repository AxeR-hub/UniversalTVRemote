import Foundation
import Network

struct MDNSHit: Identifiable {
    var id: String
    var name: String
    var serviceType: String
    var host: String
    var port: Int
    var txt: [String: String]
}

final class MDNSBrowser: @unchecked Sendable {
    private var browsers: [NWBrowser] = []
    private var continuations: [AsyncStream<MDNSHit>.Continuation] = []
    private var resolvingConnections: [NWConnection] = []
    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "tvremote.mdns")

    static let interestingTypes = [
        "_androidtvremote2._tcp",
        "_androidtvremote._tcp",
        "_googlecast._tcp",
        "_airplay._tcp",
        "_raop._tcp",
        "_lge-remote-control._tcp",
        "_spotify-connect._tcp"
    ]

    func scan(timeout: TimeInterval) async -> [MDNSHit] {
        var hits: [MDNSHit] = []
        let stream = AsyncStream<MDNSHit> { continuation in
            for type in Self.interestingTypes {
                startBrowser(type: type, continuation: continuation)
            }
            stateLock.lock()
            continuations.append(continuation)
            stateLock.unlock()
        }
        let deadlineTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self?.stop()
        }
        for await hit in stream {
            if !hits.contains(where: { $0.id == hit.id }) {
                hits.append(hit)
                tvLog("mDNS hit \(hit.serviceType) \(hit.name) \(hit.host):\(hit.port)",
                      subsystem: "discovery")
            }
        }
        deadlineTask.cancel()
        stop()
        return hits
    }

    private func startBrowser(type: String, continuation: AsyncStream<MDNSHit>.Continuation) {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            for result in results {
                self?.resolve(result: result, type: type, continuation: continuation)
            }
        }
        browser.start(queue: queue)
        stateLock.lock()
        browsers.append(browser)
        stateLock.unlock()
    }

    private func resolve(result: NWBrowser.Result, type: String,
                         continuation: AsyncStream<MDNSHit>.Continuation) {
        guard case .service(let name, _, let domain, _) = result.endpoint else { return }
        var txt: [String: String] = [:]
        if case .bonjour(let txtRecord) = result.metadata {
            txt = txtRecord.dictionary
        }

        let connection = NWConnection(to: result.endpoint, using: .tcp)
        stateLock.lock()
        resolvingConnections.append(connection)
        stateLock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                var host = ""
                var port = 0
                if let remote = connection.currentPath?.remoteEndpoint,
                   case .hostPort(let resolvedHost, let resolvedPort) = remote {
                    host = "\(resolvedHost)"
                    port = Int(resolvedPort.rawValue)
                }
                if !host.isEmpty {
                    continuation.yield(MDNSHit(
                        id: "\(type)|\(name)|\(host)|\(port)",
                        name: name,
                        serviceType: type,
                        host: host,
                        port: port,
                        txt: txt))
                }
                self?.finishResolution(connection)
            case .failed, .cancelled:
                self?.finishResolution(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func finishResolution(_ connection: NWConnection) {
        stateLock.lock()
        resolvingConnections.removeAll { $0 === connection }
        stateLock.unlock()
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func stop() {
        stateLock.lock()
        let activeBrowsers = browsers
        let activeContinuations = continuations
        let activeConnections = resolvingConnections
        browsers.removeAll()
        continuations.removeAll()
        resolvingConnections.removeAll()
        stateLock.unlock()

        activeBrowsers.forEach { $0.cancel() }
        activeContinuations.forEach { $0.finish() }
        activeConnections.forEach {
            $0.stateUpdateHandler = nil
            $0.cancel()
        }
    }
}
