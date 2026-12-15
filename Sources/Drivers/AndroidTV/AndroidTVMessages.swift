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
    static let ok: UInt64 = 200
    static let badSecret: UInt64 = 402
}

enum AndroidTVPairingField {
    static let protocolVersion = 1
    static let status = 2
    static let pairingRequest = 10
    static let pairingRequestAck = 11
    static let options = 20
    static let configuration = 30
    static let configurationAck = 31
    static let secret = 40
    static let secretAck = 41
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
    // Android TV Remote v2 uses protobuf varint-delimited messages.
    static func framed(_ message: Data) -> Data {
        var frame: [UInt8] = []
        Protobuf.appendVarint(UInt64(message.count), to: &frame)
        frame.append(contentsOf: message)
        return Data(frame)
    }

    private static func outerMessage(field: Int, payload: [UInt8]) -> Data {
        var message = Protobuf.int32(field: AndroidTVPairingField.protocolVersion, 2)
        message += Protobuf.int32(field: AndroidTVPairingField.status, Int32(AndroidTVPairingStatus.ok))
        message += Protobuf.message(field: field, payload)
        return Data(message)
    }

    static func pairingRequest(serviceName: String, clientName: String) -> Data {
        let payload = Protobuf.string(field: 1, serviceName)
            + Protobuf.string(field: 2, clientName)
        return outerMessage(field: AndroidTVPairingField.pairingRequest, payload: payload)
    }

    static func pairingOption() -> Data {
        // EncodingType.HEXADECIMAL = 3; modern Android TV shows a six-character code.
        let encoding = Protobuf.int32(field: 1, 3) + Protobuf.int32(field: 2, 6)
        let options = Protobuf.message(field: 1, encoding)
            + Protobuf.int32(field: 3, 1) // ROLE_TYPE_INPUT
        return outerMessage(field: AndroidTVPairingField.options, payload: options)
    }

    static func pairingConfiguration() -> Data {
        let encoding = Protobuf.int32(field: 1, 3) + Protobuf.int32(field: 2, 6)
        let configuration = Protobuf.message(field: 1, encoding)
            + Protobuf.int32(field: 2, 1) // ROLE_TYPE_INPUT
        return outerMessage(field: AndroidTVPairingField.configuration, payload: configuration)
    }

    static func pairingSecret(_ secret: [UInt8]) -> Data {
        return outerMessage(
            field: AndroidTVPairingField.secret,
            payload: Protobuf.bytes(field: 1, secret))
    }

    static func pairingSecret(clientCertificate: SecCertificate,
                              serverCertificate: SecCertificate,
                              pin: String) throws -> [UInt8] {
        let code = pin.uppercased()
        guard code.count == 6,
              code.allSatisfy({ $0.isASCII && ("0"..."9").contains($0) || ("A"..."F").contains($0) }),
              let checksum = UInt8(String(code.prefix(2)), radix: 16),
              let nonce = decodeHex(String(code.suffix(4))) else {
            throw DriverError.pairingFailed("Код должен содержать 6 шестнадцатеричных символов")
        }

        let client = try SelfSignedCertificate.rsaPublicKeyNumbers(from: clientCertificate)
        let server = try SelfSignedCertificate.rsaPublicKeyNumbers(from: serverCertificate)
        var input = Data()
        input.append(contentsOf: client.modulus)
        input.append(contentsOf: client.exponent)
        input.append(contentsOf: server.modulus)
        input.append(contentsOf: server.exponent)
        input.append(contentsOf: nonce)
        let digest = [UInt8](SHA256.hash(data: input))
        guard digest.first == checksum else {
            throw DriverError.pairingFailed("Контрольная часть кода не совпала. Проверьте код на экране ТВ.")
        }
        return digest
    }

    private static func decodeHex(_ value: String) -> [UInt8]? {
        let characters = Array(value)
        guard characters.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: characters.count, by: 2) {
            guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else { return nil }
            bytes.append(byte)
        }
        return bytes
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
                 AndroidTVPairingField.options,
                 AndroidTVPairingField.configurationAck,
                 AndroidTVPairingField.secretAck:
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
