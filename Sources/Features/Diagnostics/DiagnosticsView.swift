import SwiftUI
import Network

struct DiagnosticsView: View {
    let device: TVDevice
    @State private var results: [DiagnosticResult] = []
    @State private var logs: [LogEntry] = []
    @State private var running = false

    struct DiagnosticResult: Identifiable {
        var id = UUID()
        var title: String
        var success: Bool
        var detail: String
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Проверки") {
                    if running {
                        HStack {
                            ProgressView()
                            Text("Выполняется…").padding(.leading, 8)
                        }
                    }
                    ForEach(results) { result in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: result.success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(result.success ? .green : .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.title).font(.subheadline)
                                Text(result.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if results.isEmpty && !running {
                        Text("Нажмите «Запустить», чтобы проверить сеть и порты.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Журнал") {
                    ForEach(logs.suffix(80).reversed()) { entry in
                        Text(entry.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Диагностика")
            .toolbar {
                Button("Запустить") {
                    Task { await run() }
                }
            }
            .task {
                logs = await LogStore.shared.recent()
            }
        }
    }

    private func run() async {
        running = true
        results = []
        logs = await LogStore.shared.recent()

        var newResults: [DiagnosticResult] = []

        let bonjourOK = await probeBonjour()
        newResults.append(DiagnosticResult(
            title: "Доступ к локальной сети (Bonjour)",
            success: bonjourOK,
            detail: bonjourOK
                ? "mDNS-браузер запустился: разрешение получено"
                : "Не найдено ни одного сервиса. Проверьте: Настройки iOS → Конфиденциальность → Локальная сеть"))

        for port in DriverRegistry.probePorts(for: device) {
            let (ok, ms) = await probeTCP(host: device.host, port: port)
            newResults.append(DiagnosticResult(
                title: "TCP \(device.host):\(port)",
                success: ok,
                detail: ok ? "Открыт, ответ за \(ms) мс" : "Порт недоступен (ТВ выключено или порт закрыт)"))
        }

        results = newResults
        logs = await LogStore.shared.recent()
        running = false
    }

    private func probeBonjour() async -> Bool {
        let browser = MDNSBrowser()
        let hits = await browser.scan(timeout: 2.5)
        return !hits.isEmpty
    }

    private func probeTCP(host: String, port: Int) async -> (Bool, Int) {
        let started = Date()
        return await withCheckedContinuation { (cont: CheckedContinuation<(Bool, Int), Never>) in
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: UInt16(clamping: port))!,
                using: .tcp)
            let lock = NSLock()
            var resumed = false
            func finish(_ success: Bool) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                guard shouldResume else { return }
                cont.resume(returning: (success, Int(Date().timeIntervalSince(started) * 1000)))
                connection.cancel()
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed:
                    finish(false)
                case .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "tvremote.probe"))
            DispatchQueue(label: "tvremote.probe.timeout").asyncAfter(deadline: .now() + 3) {
                finish(false)
            }
        }
    }
}
