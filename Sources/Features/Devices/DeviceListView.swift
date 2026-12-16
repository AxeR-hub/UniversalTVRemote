import SwiftUI

struct DeviceListView: View {
    @StateObject private var discovery = DiscoveryService()
    @StateObject private var store = DeviceStore.shared
    @State private var showManualAdd = false
    @Binding var path: [TVDevice]

    var body: some View {
        List {
            if !discovery.foundDevices.isEmpty {
                Section("Найдено в сети") {
                    ForEach(discovery.foundDevices) { device in
                        NavigationLink(value: device) {
                            row(for: device, subtitle: device.kind.displayName)
                        }
                    }
                }
            }
            Section("Мои телевизоры") {
                if store.devices.isEmpty {
                    Text("Сохранённых ТВ пока нет. Найдите телевизор сканированием или добавьте по IP.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(store.devices) { device in
                    NavigationLink(value: device) {
                        row(for: device, subtitle: "\(device.kind.displayName) · \(device.host)")
                    }
                }
                .onDelete { indexSet in
                    let ids = indexSet.map { store.devices[$0].id }
                    for id in ids {
                        store.remove(id: id)
                    }
                }
            }
            Section {
                Button {
                    Task { await discovery.scan() }
                } label: {
                    HStack {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                        Text(discovery.isScanning ? "Поиск…" : "Искать телевизоры")
                    }
                }
                .disabled(discovery.isScanning)

                Button {
                    showManualAdd = true
                } label: {
                    HStack {
                        Image(systemName: "plus.circle")
                        Text("Добавить вручную (IP)")
                    }
                }
            }
            Section("Подсказка") {
                Text("Android TV/Google TV — сопряжение по PIN с экрана ТВ. LG webOS и Samsung Tizen — подтвердите запрос на экране телевизора.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("TV Remote")
        .navigationDestination(for: TVDevice.self) { device in
            RemoteView(device: device)
        }
        .task {
            // Unit tests use the app as their host. Avoid starting multicast and
            // subnet discovery from the test runner's UI lifecycle.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                  ProcessInfo.processInfo.environment["UTR_DISABLE_AUTO_DISCOVERY"] != "1" else {
                return
            }
            if discovery.foundDevices.isEmpty && !discovery.isScanning {
                await discovery.scan()
            }
        }
        .sheet(isPresented: $showManualAdd) {
            ManualAddView { device in
                store.save(device)
                path.append(device)
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func row(for device: TVDevice, subtitle: String) -> some View {
        HStack {
            Image(systemName: "tv")
                .foregroundStyle(.blue)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                    .font(.body)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .simultaneousGesture(TapGesture().onEnded {
            store.save(device)
            store.setLastDeviceID(device.id)
        })
    }
}

struct ManualAddView: View {
    var onAdd: (TVDevice) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var host = ""
    @State private var kind: DriverKind = .androidTV2

    var body: some View {
        NavigationStack {
            Form {
                Section("Телевизор") {
                    TextField("Название (необязательно)", text: $name)
                    TextField("IP-адрес, например 192.168.1.42", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Picker("Протокол", selection: $kind) {
                        ForEach(DriverKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                }
                Section("Сопряжение") {
                    Text(kind.pairingHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Подключиться") {
                        let device = TVDevice(
                            id: "manual|\(kind.rawValue)|\(host)",
                            name: name.isEmpty ? "TV \(host)" : name,
                            host: host.trimmingCharacters(in: .whitespaces),
                            port: kind.defaultPort,
                            kind: kind,
                            source: "manual")
                        onAdd(device)
                        dismiss()
                    }
                    .disabled(!validIP)
                }
            }
            .navigationTitle("Добавить ТВ")
            .toolbar {
                Button("Отмена") { dismiss() }
            }
        }
    }

    private var validIP: Bool {
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let value = Int(part), (0...255).contains(value) else { return false }
            return part.count == 1 || !part.hasPrefix("0")
        }
    }
}
