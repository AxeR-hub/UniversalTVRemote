import Foundation

enum ConnectionState: Equatable {
    case idle
    case connecting
    case connected
    case pairingRequired
    case disconnected
    case failed(String)

    var isUsable: Bool { self == .connected }
}

enum DriverCapability: String, Codable, CaseIterable {
    case dpad
    case pointer
    case textInput
    case voiceText
    case volume
    case absoluteVolume
    case power
    case channels
    case playback
    case apps
    case search
}

enum DriverError: LocalizedError {
    case unsupported(String)
    case connectionFailed(String)
    case pairingFailed(String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let what): return "Не поддерживается этим ТВ: \(what)"
        case .connectionFailed(let why): return "Ошибка подключения: \(why)"
        case .pairingFailed(let why): return "Сопряжение не удалось: \(why)"
        case .badResponse(let why): return "Некорректный ответ ТВ: \(why)"
        }
    }
}

struct DriverCredentials: Codable, Equatable {
    var clientKey: String?
    var pairingToken: String?
    var certificateID: String?
    var extra: [String: String] = [:]
}

protocol TVDeviceDriver: AnyObject {
    var device: TVDevice { get }
    var state: ConnectionState { get }
    var stateStream: AsyncStream<ConnectionState> { get }
    var capabilities: Set<DriverCapability> { get }
    var credentialsSink: ((DriverCredentials) -> Void)? { get set }

    func connect() async throws
    func disconnect() async
    func press(_ key: RemoteKey) async throws
    func release(_ key: RemoteKey) async throws
    func sendText(_ text: String) async throws
    func pressEnter() async throws
    func movePointer(dx: Float, dy: Float) async throws
    func clickPointer() async throws
    func scrollPointer(dx: Float, dy: Float) async throws
    func setVolume(percent: Int) async throws
    func powerToggle() async throws
    func launchApp(_ shortcut: AppShortcut) async throws
    func search(_ query: String) async throws
    func openSettings() async throws
    func openQuickSettings() async throws
}

extension TVDeviceDriver {
    var capabilities: Set<DriverCapability> { [.dpad] }

    func release(_ key: RemoteKey) async throws {}

    func sendText(_ text: String) async throws {
        throw DriverError.unsupported("ввод текста")
    }

    func pressEnter() async throws {
        try await press(.ok)
    }

    func movePointer(dx: Float, dy: Float) async throws {
        throw DriverError.unsupported("курсор")
    }

    func clickPointer() async throws {
        throw DriverError.unsupported("клик курсора")
    }

    func scrollPointer(dx: Float, dy: Float) async throws {
        throw DriverError.unsupported("прокрутка")
    }

    func setVolume(percent: Int) async throws {
        throw DriverError.unsupported("точная громкость")
    }

    func search(_ query: String) async throws {
        try await press(.search)
        try await Task.sleep(nanoseconds: 700_000_000)
        try await sendText(query)
        try await Task.sleep(nanoseconds: 400_000_000)
        try await pressEnter()
    }

    func openSettings() async throws { throw DriverError.unsupported("открытие настроек ТВ") }
    func openQuickSettings() async throws { throw DriverError.unsupported("быстрые настройки ТВ") }
}

protocol PairingDriver: TVDeviceDriver {
    func pair(pinProvider: @escaping () async throws -> String) async throws
}
