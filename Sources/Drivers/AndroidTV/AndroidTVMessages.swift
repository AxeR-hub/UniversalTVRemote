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
    static let tvInput: Int32 = 178
    static let delete: Int32 = 67
    static let moveEnd: Int32 = 123
    static let info: Int32 = 165
    static let mute: Int32 = 164
    static let enter: Int32 = 66
    static let settings: Int32 = 176
    static let tclSettings: Int32 = 4077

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
    static let remoteConfigure = 1
    static let remoteSetActive = 2
    static let remoteError = 3
    static let remotePingRequest = 8
    static let remotePingResponse = 9
    static let remoteKeyInject = 10
    static let remoteImeKeyInject = 20
    static let remoteImeBatchEdit = 21
    static let remoteImeShowRequest = 22
    static let remoteVoiceBegin = 30
    static let remoteVoicePayload = 31
    static let remoteVoiceEnd = 32
    static let remoteStart = 40
    static let remoteSetVolumeLevel = 50
    static let remoteAppLinkLaunchRequest = 90
}

enum AndroidTVRemoteDirection {
    static let startLong: Int32 = 1
    static let endLong: Int32 = 2
    static let short: Int32 = 3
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

    static func remoteConfigureResponse(features: Int32) -> Data {
        let deviceInfo = Protobuf.int32(field: 3, 1)
            + Protobuf.string(field: 4, "1")
            + Protobuf.string(field: 5, "atvremote")
            + Protobuf.string(field: 6, "1.0.0")
        let payload = Protobuf.int32(field: 1, features)
            + Protobuf.message(field: 2, deviceInfo)
        return Data(Protobuf.message(field: AndroidTVRemoteField.remoteConfigure, payload))
    }

    static func remoteSetActiveResponse(features: Int32) -> Data {
        Data(Protobuf.message(
            field: AndroidTVRemoteField.remoteSetActive,
            Protobuf.int32(field: 1, features)))
    }

    static func remoteKeyInject(keyCode: Int32, direction: Int32 = AndroidTVRemoteDirection.short) -> Data {
        let payload = Protobuf.int32(field: 1, keyCode)
            + Protobuf.int32(field: 2, direction)
        return Data(Protobuf.message(field: AndroidTVRemoteField.remoteKeyInject, payload))
    }

    static func framedKeyPress(keyCode: Int32) -> Data {
        framed(remoteKeyInject(keyCode: keyCode, direction: AndroidTVRemoteDirection.startLong))
            + framed(remoteKeyInject(keyCode: keyCode, direction: AndroidTVRemoteDirection.endLong))
    }

    static func remoteImeBatchEdit(
        _ text: String,
        imeCounter: Int32 = 0,
        fieldCounter: Int32 = 0
    ) -> Data {
        // Android Remote v2 expects the inserted text's cursor position in
        // the edit object (at the end of the supplied text), not the TV's
        // pre-edit selection offsets. Android indexes strings as UTF-16.
        let insertionOffset = Int32(text.utf16.count)
        let textObject = Protobuf.int32(field: 1, insertionOffset)
            + Protobuf.int32(field: 2, insertionOffset)
            + Protobuf.string(field: 3, text)
        let editInfo = Protobuf.int32(field: 1, 1) + Protobuf.message(field: 2, textObject)
        // RemoteImeBatchEdit wire schema: ime_counter = 1, field_counter = 2.
        let batch = Protobuf.int32(field: 1, imeCounter)
            + Protobuf.int32(field: 2, fieldCounter)
            + Protobuf.message(field: 3, editInfo)
        return Data(Protobuf.message(field: AndroidTVRemoteField.remoteImeBatchEdit, batch))
    }

    static func remoteAppLinkLaunchRequest(appLink: String) -> Data {
        Data(Protobuf.message(
            field: AndroidTVRemoteField.remoteAppLinkLaunchRequest,
            Protobuf.string(field: 1, appLink)))
    }

    static func remotePingResponse(value: Int32) -> Data {
        Data(Protobuf.message(
            field: AndroidTVRemoteField.remotePingResponse,
            Protobuf.int32(field: 1, value)))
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
        var featureMask: Int32?
        var deviceModel: String?
        var deviceVendor: String?
        var pingValue: Int32?
        var started: Bool?
        var errorCode: Int32?
        var imeCounter: Int32?
        var imeFieldCounter: Int32?
        var hasIMEField = false
        var fieldText: String?
        var selectionStart: Int32?
        var selectionEnd: Int32?
    }

    static func parseRemote(_ bytes: [UInt8]) -> RemoteMessage? {
        var reader = Protobuf.Reader(bytes)
        var result = RemoteMessage()
        let ok = reader.forEachField { reader, field, wire in
            guard wire == .lengthDelimited, let sub = reader.readLengthDelimited() else { return false }
            result.payloadField = field
            var subReader = Protobuf.Reader(sub)
            while !subReader.isAtEnd {
                guard let (subField, subWire) = subReader.readTag() else { return false }
                switch (field, subField) {
                case (AndroidTVRemoteField.remoteConfigure, 1):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.featureMask = Int32(truncatingIfNeeded: value)
                case (AndroidTVRemoteField.remoteConfigure, 2):
                    guard subWire == .lengthDelimited, let info = subReader.readLengthDelimited() else { return false }
                    var deviceInfo = Protobuf.Reader(info)
                    guard deviceInfo.forEachField({ reader, infoField, wire in
                        switch infoField {
                        case 1, 2:
                            guard wire == .lengthDelimited, let bytes = reader.readLengthDelimited() else { return false }
                            let value = String(bytes: bytes, encoding: .utf8)
                            if infoField == 1 { result.deviceModel = value }
                            else { result.deviceVendor = value }
                            return true
                        default:
                            return reader.skip(wire: wire)
                        }
                    }) else { return false }
                case (AndroidTVRemoteField.remotePingRequest, 1):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.pingValue = Int32(truncatingIfNeeded: value)
                case (AndroidTVRemoteField.remoteStart, 1):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.started = value != 0
                case (AndroidTVRemoteField.remoteError, 1):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.errorCode = Int32(truncatingIfNeeded: value)
                case (AndroidTVRemoteField.remoteImeBatchEdit, 1):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.imeCounter = Int32(truncatingIfNeeded: value)
                case (AndroidTVRemoteField.remoteImeBatchEdit, 2):
                    guard subWire == .varint, let value = subReader.readVarint() else { return false }
                    result.imeFieldCounter = Int32(truncatingIfNeeded: value)
                case (AndroidTVRemoteField.remoteImeKeyInject, 1):
                    // RemoteAppInfo.counter is the IME text counter.
                    guard subWire == .lengthDelimited,
                          let nested = subReader.readLengthDelimited() else { return false }
                    var nestedReader = Protobuf.Reader(nested)
                    while !nestedReader.isAtEnd {
                        guard let (nestedField, nestedWire) = nestedReader.readTag() else { return false }
                        if nestedField == 1, nestedWire == .varint,
                           let value = nestedReader.readVarint() {
                            result.imeCounter = Int32(truncatingIfNeeded: value)
                        } else if !nestedReader.skip(wire: nestedWire) {
                            return false
                        }
                    }
                case (AndroidTVRemoteField.remoteImeKeyInject, 2):
                    // RemoteTextFieldStatus.counter_field is the focused field id.
                    guard subWire == .lengthDelimited,
                          let nested = subReader.readLengthDelimited() else { return false }
                    result.hasIMEField = true
                    var nestedReader = Protobuf.Reader(nested)
                    while !nestedReader.isAtEnd {
                        guard let (nestedField, nestedWire) = nestedReader.readTag() else { return false }
                        if nestedField == 2, nestedWire == .lengthDelimited,
                           let value = nestedReader.readLengthDelimited() {
                            result.fieldText = String(bytes: value, encoding: .utf8)
                        } else if nestedWire == .varint, let value = nestedReader.readVarint() {
                            switch nestedField {
                            case 1:
                                result.imeFieldCounter = Int32(truncatingIfNeeded: value)
                            case 3:
                                result.selectionStart = Int32(truncatingIfNeeded: value)
                            case 4:
                                result.selectionEnd = Int32(truncatingIfNeeded: value)
                            default:
                                break
                            }
                        } else if !nestedReader.skip(wire: nestedWire) {
                            return false
                        }
                    }
                case (AndroidTVRemoteField.remoteImeShowRequest, 2):
                    // Show requests carry the text field status, not app info.
                    guard subWire == .lengthDelimited,
                          let nested = subReader.readLengthDelimited() else { return false }
                    result.hasIMEField = true
                    var nestedReader = Protobuf.Reader(nested)
                    while !nestedReader.isAtEnd {
                        guard let (nestedField, nestedWire) = nestedReader.readTag() else { return false }
                        if nestedField == 2, nestedWire == .lengthDelimited,
                           let value = nestedReader.readLengthDelimited() {
                            result.fieldText = String(bytes: value, encoding: .utf8)
                        } else if nestedWire == .varint, let value = nestedReader.readVarint() {
                            switch nestedField {
                            case 1:
                                result.imeFieldCounter = Int32(truncatingIfNeeded: value)
                            case 3:
                                result.selectionStart = Int32(truncatingIfNeeded: value)
                            case 4:
                                result.selectionEnd = Int32(truncatingIfNeeded: value)
                            default:
                                break
                            }
                        } else if !nestedReader.skip(wire: nestedWire) {
                            return false
                        }
                    }
                default:
                    if !subReader.skip(wire: subWire) { return false }
                }
            }
            return true
        }
        return ok ? result : nil
    }

}


struct AndroidTVIMEState {
    private var focusedCounter: Int32?
    private var focusedFieldCounter: Int32?
    private var batchCounter: Int32 = 0
    private var batchFieldCounter: Int32?
    private var focusLost = false

    var counter: Int32 { focusedCounter ?? batchCounter }
    var fieldCounter: Int32 { focusedFieldCounter ?? batchFieldCounter ?? 0 }
    var hasField: Bool { !focusLost && (focusedFieldCounter != nil || batchFieldCounter != nil) }

    mutating func update(from message: AndroidTVMessages.RemoteMessage) {
        switch message.payloadField {
        case AndroidTVRemoteField.remoteImeKeyInject:
            focusedCounter = message.imeCounter.flatMap { $0 == 0 ? nil : $0 }
            focusedFieldCounter = message.hasIMEField ? message.imeFieldCounter ?? 0 : nil
            batchCounter = 0
            batchFieldCounter = nil
            focusLost = !message.hasIMEField
        case AndroidTVRemoteField.remoteImeShowRequest where message.hasIMEField:
            focusedFieldCounter = message.imeFieldCounter ?? 0
            focusLost = false
        case AndroidTVRemoteField.remoteImeBatchEdit:
            if let counter = message.imeCounter { batchCounter = counter }
            if let field = message.imeFieldCounter { batchFieldCounter = field }
        default:
            break
        }
    }
}
