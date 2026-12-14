import Foundation

@MainActor
final class DeviceStore: ObservableObject {
    static let shared = DeviceStore()

    @Published private(set) var devices: [TVDevice] = []

    private let devicesKey = "saved.devices"
    private let defaults = UserDefaults.standard

    private init() {
        if let data = defaults.data(forKey: devicesKey),
           let saved = try? JSONDecoder().decode([TVDevice].self, from: data) {
            devices = saved
        }
    }

    func save(_ device: TVDevice) {
        devices.removeAll { $0.id == device.id }
        devices.insert(device, at: 0)
        persist()
    }

    func remove(id: String) {
        devices.removeAll { $0.id == id }
        KeychainStore.remove(account: "credentials.\(id)")
        if let certID = credentials(for: TVDevice(id: id, name: "", host: "", port: 0, kind: .dlna)).certificateID {
            KeychainStore.deletePrivateKey(tag: "key.\(certID)")
            KeychainStore.remove(account: "cert.\(certID)")
        }
        persist()
    }

    func credentials(for device: TVDevice) -> DriverCredentials {
        guard let data = KeychainStore.getData(account: "credentials.\(device.id)"),
              let stored = try? JSONDecoder().decode(DriverCredentials.self, from: data) else {
            return DriverCredentials()
        }
        return stored
    }

    func updateCredentials(for device: TVDevice, mutate: (inout DriverCredentials) -> Void) {
        var credentials = credentials(for: device)
        mutate(&credentials)
        if let data = try? JSONEncoder().encode(credentials) {
            try? KeychainStore.setData(data, account: "credentials.\(device.id)")
        }
    }

    func lastDeviceID() -> String? {
        defaults.string(forKey: "last.device.id")
    }

    func setLastDeviceID(_ id: String?) {
        defaults.set(id, forKey: "last.device.id")
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(devices) {
            defaults.set(data, forKey: devicesKey)
        }
    }
}
