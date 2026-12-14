import SwiftUI

@main
struct RemoteApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    @StateObject private var store = DeviceStore.shared
    @State private var path: [TVDevice] = []

    var body: some View {
        NavigationStack(path: $path) {
            DeviceListView(path: $path)
                .task { await autoReconnect() }
        }
    }

    private func autoReconnect() async {
        guard path.isEmpty, let lastID = store.lastDeviceID() else { return }
        if let device = store.devices.first(where: { $0.id == lastID }) {
            path = [device]
        }
    }
}
