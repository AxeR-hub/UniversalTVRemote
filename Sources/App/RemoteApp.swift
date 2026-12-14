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
    @State private var path: [TVDevice] = []

    var body: some View {
        NavigationStack(path: $path) {
            DeviceListView(path: $path)
        }
    }
}
