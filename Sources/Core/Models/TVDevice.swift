import Foundation

enum DriverKind: String, Codable, CaseIterable, Identifiable {
    case androidTV2
    case androidTVLegacy
    case webOS
    case tizen
    case dlna

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .androidTV2: return "Android TV / Google TV (v2)"
        case .androidTVLegacy: return "Android TV (legacy v1)"
        case .webOS: return "LG webOS"
        case .tizen: return "Samsung Tizen"
        case .dlna: return "UPnP / DLNA"
        }
    }

    var defaultPort: Int {
        switch self {
        case .androidTV2, .androidTVLegacy: return 6466
        case .webOS: return 3000
        case .tizen: return 8001
        case .dlna: return 49152
        }
    }

    var pairingCodeLength: Int {
        switch self {
        case .androidTV2: return 6
        case .androidTVLegacy: return 4
        case .webOS, .tizen, .dlna: return 0
        }
    }

    func normalizedPairingCode(_ value: String) -> String {
        let hexadecimal = value.uppercased().filter { character in
            guard let ascii = character.asciiValue else { return false }
            return (48...57).contains(ascii) || (65...70).contains(ascii)
        }
        return String(hexadecimal.prefix(pairingCodeLength))
    }

    var pairingCodeLength: Int {
        switch self {
        case .androidTV2: return 6
        case .androidTVLegacy: return 4
        case .webOS, .tizen, .dlna: return 0
        }
    }

    func normalizedPairingCode(_ value: String) -> String {
        let hexadecimal = value.uppercased().filter { character in
            guard let ascii = character.asciiValue else { return false }
            return (48...57).contains(ascii) || (65...70).contains(ascii)
        }
        return String(hexadecimal.prefix(pairingCodeLength))
    }

    var pairingHint: String {
        switch self {
        case .androidTV2:
            return "На экране телевизора появится 6-значный шестнадцатеричный код (0–9, A–F)."
        case .androidTVLegacy:
            return "На экране телевизора появится 4-значный шестнадцатеричный код (0–9, A–F)."
        case .webOS:
            return "На экране телевизора появится запрос подключения — нажмите «Да» / «Разрешить»."
        case .tizen:
            return "На экране телевизора подтвердите «Разрешить» для этого устройства."
        case .dlna:
            return "Сопряжение не требуется: управление мультимедиа и громкостью через UPnP."
        }
    }
}

struct TVDevice: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var brand: String
    var model: String
    var host: String
    var port: Int
    var kind: DriverKind
    var source: String
    var descriptionURL: String?

    init(id: String? = nil,
         name: String,
         brand: String = "",
         model: String = "",
         host: String,
         port: Int,
         kind: DriverKind,
         source: String = "",
         descriptionURL: String? = nil) {
        self.id = id ?? "\(kind.rawValue)|\(host)|\(port)"
        self.name = name
        self.brand = brand
        self.model = model
        self.host = host
        self.port = port
        self.kind = kind
        self.source = source
        self.descriptionURL = descriptionURL
    }

    var displayName: String {
        let extra = [brand, model].filter { !$0.isEmpty }.joined(separator: " ")
        return extra.isEmpty ? name : "\(name) (\(extra))"
    }
}
