import Foundation

enum Protobuf {
    enum WireType: UInt8 {
        case varint = 0
        case fixed64 = 1
        case lengthDelimited = 2
        case fixed32 = 5
    }

    static func appendVarint(_ value: UInt64, to out: inout [UInt8]) {
        var v = value
        while true {
            let byte = UInt8(truncatingIfNeeded: v & 0x7F)
            v >>= 7
            if v != 0 {
                out.append(byte | 0x80)
            } else {
                out.append(byte)
                break
            }
        }
    }

    static func tag(field: Int, wire: WireType) -> [UInt8] {
        var out: [UInt8] = []
        appendVarint(UInt64(field) << 3 | UInt64(wire.rawValue), to: &out)
        return out
    }

    static func int32(field: Int, _ value: Int32) -> [UInt8] {
        var out = tag(field: field, wire: .varint)
        appendVarint(UInt64(bitPattern: Int64(value)), to: &out)
        return out
    }

    static func string(field: Int, _ value: String) -> [UInt8] {
        var out = tag(field: field, wire: .lengthDelimited)
        let bytes = Array(value.utf8)
        appendVarint(UInt64(bytes.count), to: &out)
        out.append(contentsOf: bytes)
        return out
    }

    static func bytes(field: Int, _ value: [UInt8]) -> [UInt8] {
        var out = tag(field: field, wire: .lengthDelimited)
        appendVarint(UInt64(value.count), to: &out)
        out.append(contentsOf: value)
        return out
    }

    static func message(field: Int, _ submessage: [UInt8]) -> [UInt8] {
        bytes(field: field, submessage)
    }

    struct Reader {
        let bytes: [UInt8]
        var offset = 0

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
        }

        var isAtEnd: Bool { offset >= bytes.count }

        mutating func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            var count = 0
            while offset < bytes.count {
                let byte = bytes[offset]
                offset += 1
                count += 1

                // A UInt64 varint is at most ten bytes; the tenth byte may
                // contain only bit zero.
                if count == 10 && byte > 1 { return nil }
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                if count == 10 { return nil }
                shift += 7
            }
            return nil
        }

        mutating func readTag() -> (field: Int, wire: WireType)? {
            guard let key = readVarint() else { return nil }
            let fieldNumber = key >> 3
            guard fieldNumber > 0,
                  fieldNumber <= 0x1FFF_FFFF,
                  let wire = WireType(rawValue: UInt8(truncatingIfNeeded: key & 0x07)) else {
                return nil
            }
            return (Int(fieldNumber), wire)
        }

        mutating func readLengthDelimited() -> [UInt8]? {
            guard let length = readVarint(),
                  length <= UInt64(bytes.count - offset) else { return nil }
            let slice = Array(bytes[offset..<(offset + Int(length))])
            offset += Int(length)
            return slice
        }

        mutating func skip(wire: WireType) -> Bool {
            switch wire {
            case .varint:
                return readVarint() != nil
            case .fixed64:
                guard offset + 8 <= bytes.count else { return false }
                offset += 8
                return true
            case .lengthDelimited:
                return readLengthDelimited() != nil
            case .fixed32:
                guard offset + 4 <= bytes.count else { return false }
                offset += 4
                return true
            }
        }

        mutating func forEachField(_ body: (inout Self, Int, WireType) -> Bool) -> Bool {
            while !isAtEnd {
                guard let (field, wire) = readTag() else { return false }
                guard body(&self, field, wire) else { return false }
            }
            return true
        }
    }

    static func parsesCompletely(_ bytes: [UInt8]) -> Bool {
        var reader = Reader(bytes)
        return reader.forEachField { reader, _, wire in
            reader.skip(wire: wire)
        }
    }
}
