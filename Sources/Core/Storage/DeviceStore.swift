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
        // Read credentials before deleting them so certificate-backed Android TV
        // identities can be removed from Keychain as well.
        let removedDevice = devices.first { $0.id == id }
        let credentialData = KeychainStore.getData(account: "credentials.\(id)")
        let storedCredentials = credentialData.flatMap {
            try? JSONDecoder().decode(DriverCredentials.self, from: $0)
        }

        devices.removeAll { $0.id == id }
        KeychainStore.remove(account: "credentials.\(id)")

        if let host = removedDevice?.host.lowercased() {
            for port in [3001, 6466, 6467, 8002] {
                KeychainStore.remove(account: "tls.pin.\(host).\(port)")
            }
        }

        if let certificateID = storedCredentials?.certificateID {
            if let certificateData = KeychainStore.getData(account: "cert.\(certificateID)") {
                KeychainStore.removeCertificate(data: certificateData)
            }
            KeychainStore.deletePrivateKey(tag: "key.\(certificateID)")
            KeychainStore.remove(account: "cert.\(certificateID)")
        }

        if defaults.string(forKey: "last.device.id") == id {
            defaults.removeObject(forKey: "last.device.id")
        }
        persist()
    }

    func resetTLSTrust(for device: TVDevice) {
        let ports: [Int]
        switch device.kind {
        case .androidTV2, .androidTVLegacy:
            ports = [6466, 6467]
        case .webOS:
            ports = [3001]
        case .tizen:
            ports = [8002]
        case .dlna:
            ports = []
        }
        let host = device.host.lowercased()
        for port in ports {
            KeychainStore.remove(account: "tls.pin.\\(host).\\(port)")
        }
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
