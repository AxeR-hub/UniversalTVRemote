import Foundation
import CryptoKit

enum AndroidTVKeyAction {
    static let down: Int32 = 0
    static let up: Int32 = 1
}

enum AndroidTVKeyCode {
    static let back: Int32 = 4
    static let home: Int32 = 3
    static let dpadUp: Int32 = 19
    static let dpadDown: Int32 = 20
    static let dpadLeft: Int32 = 21
    static let dpadRight: Int32 = 22
    static let dpadCenter: Int32 = 23
    static let volumeUp: Int32 = 24
    static let volumeDown: Int32 = 25
    static let power: Int32 = 26
    static let search: Int32 = 84
    static let playPause: Int32 = 85
    static let mediaStop: Int32 = 86
    static let rewind: Int32 = 89
    static let fastForward: Int32 = 90
    static let menu: Int32 = 82
    static let channelUp: Int32 = 166
    static let channelDown: Int32 = 167
    static let tvInput: Int32 = 170
    static let info: Int32 = 165
    static let mute: Int32 = 164
    static let enter: Int32 = 66

    static func code(for key: RemoteKey) -> Int32 {
        switch key {
        case .power: return power
        case .volumeUp: return volumeUp
        case .volumeDown: return volumeDown
        case .mute: return mute
        case .channelUp: return channelUp
        case .channelDown: return channelDown
        case .home: return home
        case .back: return back
        case .menu: return menu
        case .ok: return dpadCenter
        case .source: return tvInput
        case .info: return info
        case .search: return search
        case .up: return dpadUp
        case .down: return dpadDown
        case .left: return dpadLeft
        case .right: return dpadRight
        case .playPause: return playPause
        case .stop: return mediaStop
        case .rewind: return rewind
        case .fastForward: return fastForward
        }
    }
}

enum AndroidTVPairingStatus {
    static let ok: UInt64 = 1
    static let badPin: UInt64 = 2
}

enum AndroidTVPairingField {
    static let status = 1
    static let protocolVersion = 2
    static let pairingRequest = 3
    static let pairingRequestAck = 4
    static let pairingOption = 5
    static let pairingOptionAck = 6
    static let pairingConfiguration = 7
    static let pairingConfigurationAck = 8
    static let pairingSecret = 9
    static let pairingSecretAck = 10
}

enum AndroidTVRemoteField {
    static let protocolVersion = 1
    static let remoteStart = 2
    static let remoteStartAck = 3
    static let remoteStop = 4
    static let remoteStopAck = 5
    static let remoteConfigure = 6
    static let remoteConfigureAck = 7
    static let remoteMenuData = 12
    static let remoteButtonPress = 15
    static let remoteButtonPressAck = 16
    static let remoteButtonRelease = 17
    static let remoteButtonReleaseAck = 18
    static let remoteError = 19
    static let remotePing = 20
    static let remotePingAck = 21
    static let remoteSetActive = 22
    static let remoteImeKeyCode = 24
    static let remoteImeBuffer = 26
    static let remoteVoiceBegin = 30
    static let remoteVoicePayload = 31
    static let remoteVoiceEnd = 32
    static let remoteAppLinkLaunchRequest = 34
}

enum AndroidTVMessages {
    // Android TV Remote v2 messages are prefixed by a 4-byte big-endian length.
    static func framed(_ message: Data) -> Data {
        let length = UInt32(clamping: message.count)
        var frame = Data([
            UInt8(truncatingIfNeeded: length >> 24),
            UInt8(truncatingIfNeeded: length >> 16),
            UInt8(truncatingIfNeeded: length >> 8),
            UInt8(truncatingIfNeeded: length)
        ])
        frame.append(message)
        return frame
    }

    static func pairingRequest(serviceName: String, clientName: String) -> Data {
        var payload = Protobuf.string(field: 1, serviceName)
        payload += Protobuf.string(field: 2, clientName)
        return Data(Protobuf.message(field: AndroidTVPairingField.pairingRequest, payload))
    }

    static func pairingOption() -> Data {
        let encoding = Protobuf.int32(field: 1, 1)
        let output = Protobuf.message(field: 1, encoding)
        let input = Protobuf.message(field: 2, encoding)
        return Data(Protobuf.message(field: AndroidTVPairingField.pairingOption, output + input))
    }

    static func pairingConfiguration(serviceName: String, clientName: String) -> Data {
        let encoding = Protobuf.int32(field: 1, 1)
        let input = Protobuf.message(field: 3, encoding)
        let output = Protobuf.message(field: 4, encoding)
        var payload = Protobuf.string(field: 1, serviceName)
        payload += Protobuf.string(field: 2, clientName)
        payload += input + output
        payload += Protobuf.int32(field: 5, 1)
        return Data(Protobuf.message(field: AndroidTVPairingField.pairingConfiguration, payload))
    }

    static func pairingSecret(_ secret: [UInt8]) -> Data {
        Data(Protobuf.message(field: AndroidTVPairingField.pairingSecret, Protobuf.bytes(field: 1, secret)))
    }

    static func remoteStart(deviceName: String) -> Data {
        var payload = Protobuf.string(field: 1, deviceName)
        payload += Protobuf.int32(field: 3, 1920)
        payload += Protobuf.int32(field: 4, 1080)
        return Data(Protobuf.message(field: AndroidTVRemoteField.remoteStart, payload))
    }

    static func remoteSetActive() -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remoteSetActive, [0x08, 0x01]))
    }

    static func remoteButtonPress(keyCode: Int32) -> Data {
        let payload = Protobuf.int32(field: 1, keyCode) + Protobuf.int32(field: 2, AndroidTVKeyAction.down)
        return Data(Protobuf.message(field: AndroidTVRemoteField.remoteButtonPress, payload))
    }

    static func remoteButtonRelease(keyCode: Int32) -> Data {
        let payload = Protobuf.int32(field: 1, keyCode) + Protobuf.int32(field: 2, AndroidTVKeyAction.up)
        return Data(Protobuf.message(field: AndroidTVRemoteField.remoteButtonRelease, payload))
    }

    static func remoteImeBuffer(_ text: String) -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remoteImeBuffer, Protobuf.string(field: 1, text)))
    }

    static func remoteImeKeyCode(_ code: Int32) -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remoteImeKeyCode, Protobuf.int32(field: 1, code)))
    }

    static func remoteVoiceBegin(dataLength: Int32) -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remoteVoiceBegin, Protobuf.int32(field: 1, dataLength)))
    }

    static func remoteVoicePayload(_ chunk: [UInt8]) -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remoteVoicePayload, Protobuf.bytes(field: 1, chunk)))
    }

    static func remoteVoiceEnd() -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remoteVoiceEnd, []))
    }

    static func remoteAppLinkLaunchRequest(packageName: String) -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remoteAppLinkLaunchRequest,
                              Protobuf.string(field: 1, packageName)))
    }

    static func remotePing() -> Data {
        Data(Protobuf.message(field: AndroidTVRemoteField.remotePing, []))
    }

    struct PairingMessage {
        var status: UInt64 = 0
        var payloadField = 0
        var serverName: String?
    }

    static func parsePairing(_ bytes: [UInt8]) -> PairingMessage? {
        var reader = Protobuf.Reader(bytes)
        var result = PairingMessage()
        let ok = reader.forEachField { reader, field, wire in
            switch field {
            case AndroidTVPairingField.status:
                guard wire == .varint, let value = reader.readVarint() else { return false }
                result.status = value
                return true
            case AndroidTVPairingField.protocolVersion:
                return reader.skip(wire: wire)
            case AndroidTVPairingField.pairingRequestAck,
                 AndroidTVPairingField.pairingOptionAck,
                 AndroidTVPairingField.pairingConfigurationAck,
                 AndroidTVPairingField.pairingSecretAck:
                guard wire == .lengthDelimited,
                      let sub = reader.readLengthDelimited() else { return false }
                result.payloadField = field
                var subReader = Protobuf.Reader(sub)
                while !subReader.isAtEnd {
                    guard let (subField, subWire) = subReader.readTag() else { return false }
                    if subField == 1, subWire == .lengthDelimited,
                       let name = subReader.readLengthDelimited(),
                       let text = String(data: Data(name), encoding: .utf8) {
                        result.serverName = text
                    } else if !subReader.skip(wire: subWire) {
                        return false
                    }
                }
                return true
            default:
                return reader.skip(wire: wire)
            }
        }
        return ok ? result : nil
    }

    struct RemoteMessage {
        var payloadField = 0
        var errorCode: Int32?
        var keyCode: Int32?
    }

    static func parseRemote(_ bytes: [UInt8]) -> RemoteMessage? {
        var reader = Protobuf.Reader(bytes)
        var result = RemoteMessage()
        let ok = reader.forEachField { reader, field, wire in
            if field == AndroidTVRemoteField.protocolVersion {
                return reader.skip(wire: wire)
            }
            guard wire == .lengthDelimited, let sub = reader.readLengthDelimited() else { return false }
            result.payloadField = field
            var subReader = Protobuf.Reader(sub)
            while !subReader.isAtEnd {
                guard let (subField, subWire) = subReader.readTag() else { return false }
                switch (field, subField) {
                case (AndroidTVRemoteField.remoteError, 1):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.errorCode = Int32(truncatingIfNeeded: value)
                case (AndroidTVRemoteField.remoteButtonPress, 1),
                     (AndroidTVRemoteField.remoteButtonRelease, 1):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.keyCode = Int32(truncatingIfNeeded: value)
                default:
                    if !subReader.skip(wire: subWire) {
                        return false
                    }
                }
            }
            return true
        }
        return ok ? result : nil
    }

    static func pairingSecret(clientName: String, serverName: String, pin: String, reversedOrder: Bool = false) -> [UInt8] {
        let parts = reversedOrder
            ? Array(serverName.utf8) + Array(clientName.utf8) + Array(pin.utf8)
            : Array(clientName.utf8) + Array(serverName.utf8) + Array(pin.utf8)
        return [UInt8](SHA256.hash(data: Data(parts)))
    }
}
