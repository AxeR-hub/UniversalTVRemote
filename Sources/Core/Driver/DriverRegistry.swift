import Foundation

enum DriverRegistry {
    @MainActor
    static func makeDriver(device: TVDevice, credentials: DriverCredentials) -> TVDeviceDriver {
        switch device.kind {
        case .androidTV2:
            return AndroidTVRemote2Driver(device: device, credentials: credentials)
        case .androidTVLegacy:
            return AndroidTVLegacyDriver(device: device, credentials: credentials)
        case .webOS:
            return LGWebOSDriver(device: device, credentials: credentials)
        case .tizen:
            return SamsungTizenDriver(device: device, credentials: credentials)
        case .dlna:
            return DLNADriver(device: device, credentials: credentials)
        }
    }

    static func probePorts(for device: TVDevice) -> [Int] {
        switch device.kind {
        case .androidTV2, .androidTVLegacy: return [6466, 6467]
        case .webOS: return [3001, 3000]
        case .tizen: return [8002, 8001]
        case .dlna: return [device.port]
        }
    }
}
