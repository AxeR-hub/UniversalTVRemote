import Foundation

struct LogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let subsystem: String
    let message: String

    var text: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return "\(formatter.string(from: date)) [\(subsystem)] \(message)"
    }
}

actor LogStore {
    static let shared = LogStore()

    private var entries: [LogEntry] = []
    private let limit = 500

    func log(_ message: String, subsystem: String) {
        entries.append(LogEntry(date: Date(), subsystem: subsystem, message: message))
        if entries.count > limit {
            entries.removeFirst(entries.count - limit)
        }
    }

    func recent() -> [LogEntry] {
        entries
    }

    func clear() {
        entries.removeAll()
    }
}

func tvLog(_ message: String, subsystem: String) {
    Task { await LogStore.shared.log(message, subsystem: subsystem) }
}
