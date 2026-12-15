import Foundation

final class ProtobufMessageStream: @unchecked Sendable {
    private static let maximumFrameLength: UInt32 = 1_000_000
    private var buffer: [UInt8] = []
    private var handler: (([UInt8]) -> Void)?
    private var pendingMessages: [[UInt8]] = []
    private var deliveryQueue: [[UInt8]] = []
    private var isDelivering = false
    private let maximumPendingMessages = 64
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
            if newValue != nil {
                deliveryQueue.append(contentsOf: pendingMessages)
                pendingMessages.removeAll(keepingCapacity: true)
            }
            let shouldDrain = newValue != nil && !isDelivering && !deliveryQueue.isEmpty
            if shouldDrain { isDelivering = true }
            lock.unlock()

            if shouldDrain {
                drainMessages()
            }
        }
    }

    func append(_ data: Data) {
        lock.lock()
        buffer.append(contentsOf: [UInt8](data))
        var messages: [[UInt8]] = []
        while let message = extractMessage() {
            messages.append(message)
        }

        if handler == nil {
            for message in messages {
                if pendingMessages.count == maximumPendingMessages {
                    pendingMessages.removeFirst()
                }
                pendingMessages.append(message)
            }
        } else {
            deliveryQueue.append(contentsOf: messages)
        }

        let shouldDrain = handler != nil && !isDelivering && !deliveryQueue.isEmpty
        if shouldDrain { isDelivering = true }
        lock.unlock()

        if shouldDrain {
            drainMessages()
        }
    }

    func reset() {
        lock.lock()
        buffer.removeAll()
        pendingMessages.removeAll()
        deliveryQueue.removeAll()
        lock.unlock()
    }

    /// Serially drains messages outside the lock. This preserves TCP frame order
    /// even when a frame arrives while a new handler is draining early messages.
    private func drainMessages() {
        while true {
            lock.lock()
            guard let currentHandler = handler, !deliveryQueue.isEmpty else {
                isDelivering = false
                lock.unlock()
                return
            }
            let message = deliveryQueue.removeFirst()
            lock.unlock()
            currentHandler(message)
        }
    }

    // Android TV Remote v2 uses protobuf delimited messages: a varint
    // length followed by exactly that many protobuf bytes.
    private func extractMessage() -> [UInt8]? {
        while !buffer.isEmpty {
            var length: UInt64 = 0
            var shift: UInt64 = 0
            var prefixLength = 0
            var hasCompleteLength = false

            for byte in buffer {
                prefixLength += 1
                if prefixLength > 10 || (prefixLength == 10 && byte > 1) {
                    buffer.removeAll()
                    return nil
                }
                length |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 {
                    hasCompleteLength = true
                    break
                }
                shift += 7
            }

            guard hasCompleteLength else { return nil }
            guard length >= 1, length <= UInt64(Self.maximumFrameLength) else {
                buffer.removeAll()
                return nil
            }

            let totalLength = prefixLength + Int(length)
            guard buffer.count >= totalLength else { return nil }

            let payload = Array(buffer[prefixLength..<totalLength])
            buffer.removeFirst(totalLength)
            if Protobuf.parsesCompletely(payload) {
                return payload
            }
            // Skip malformed complete frames and continue with the next one.
        }
        return nil
    }
}
}
