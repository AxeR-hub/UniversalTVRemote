import Foundation

final class ProtobufMessageStream: @unchecked Sendable {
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

    private func extractMessage() -> [UInt8]? {
        if let message = takeWholeBufferMessage() {
            return message
        }
        return takeLengthPrefixedMessage()
    }

    private func takeWholeBufferMessage() -> [UInt8]? {
        guard !buffer.isEmpty else { return nil }
        var reader = Protobuf.Reader(buffer)
        let valid = reader.forEachField { reader, _, wire in
            reader.skip(wire: wire)
        }
        guard valid, reader.isAtEnd else { return nil }
        let message = buffer
        buffer.removeAll()
        return message
    }

    private func takeLengthPrefixedMessage() -> [UInt8]? {
        guard buffer.count >= 4 else { return nil }
        let length = (UInt32(buffer[0]) << 24)
            | (UInt32(buffer[1]) << 16)
            | (UInt32(buffer[2]) << 8)
            | UInt32(buffer[3])
        guard length >= 1, length <= 1_000_000 else { return nil }
        let total = 4 + Int(length)
        guard buffer.count >= total else { return nil }
        let payload = Array(buffer[4..<total])
        guard Protobuf.parsesCompletely(payload) else { return nil }
        buffer.removeFirst(total)
        return payload
    }
}
