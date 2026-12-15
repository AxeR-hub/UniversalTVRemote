import Foundation

final class ProtobufMessageStream: @unchecked Sendable {
    private static let maximumFrameLength: UInt32 = 1_000_000
    private var buffer: [UInt8] = []
    private var handler: (([UInt8]) -> Void)?
    private let lock = NSLock()

    var onMessage: (([UInt8]) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return handler
        }
        set {
            lock.lock()
            handler = newValue
            lock.unlock()
        }
    }

    func append(_ data: Data) {
        lock.lock()
        buffer.append(contentsOf: [UInt8](data))
        var messages: [[UInt8]] = []
        while let message = extractMessage() {
            messages.append(message)
        }
        let handlerCopy = handler
        lock.unlock()
        for message in messages {
            handlerCopy?(message)
        }
    }

    func reset() {
        lock.lock()
        buffer.removeAll()
        lock.unlock()
    }

    // Android TV Remote v2 uses a four-byte, big-endian length prefix for
    // every protobuf message. Never interpret an arbitrary TCP buffer as a
    // complete protobuf message: TCP does not preserve message boundaries.
    private func extractMessage() -> [UInt8]? {
        while buffer.count >= 4 {
            let length = (UInt32(buffer[0]) << 24)
                | (UInt32(buffer[1]) << 16)
                | (UInt32(buffer[2]) << 8)
                | UInt32(buffer[3])

            guard length >= 1, length <= Self.maximumFrameLength else {
                // The stream is no longer aligned with the protocol. Drop the
                // invalid buffered data rather than retaining an unbounded buffer.
                buffer.removeAll()
                return nil
            }

            let total = 4 + Int(length)
            guard buffer.count >= total else { return nil }

            let payload = Array(buffer[4..<total])
            buffer.removeFirst(total)

            if Protobuf.parsesCompletely(payload) {
                return payload
            }
            // Ignore a malformed complete frame and continue with the next one.
        }
        return nil
    }
}
