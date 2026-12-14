import Foundation

func withTimeout(seconds: Double, message: String,
                 _ body: @escaping () async throws -> Void) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            try await body()
        }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw DriverError.connectionFailed(message)
        }
        do {
            try await group.next()
        } catch {
            group.cancelAll()
            try? await group.waitForAll()
            throw error
        }
        group.cancelAll()
        try? await group.waitForAll()
    }
}
