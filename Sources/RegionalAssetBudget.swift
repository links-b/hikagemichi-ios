import Foundation

/// Mirrors the application refill rate while leaving room for other API features.
actor RegionalAssetBudget {
    static let shared = RegionalAssetBudget()
    private let clock = ContinuousClock()
    // Reserve 96 of the server's 120 credits for a walking and environmental route pair.
    private static let capacity = 24.0
    private var updated = ContinuousClock.now
    private var balance = capacity
    private var configuredRevision: UUID?

    private func reserve(_ cost: Double, revision: UUID) async throws {
        while true {
            try Task.checkCancellation()
            guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }
            let now = clock.now
            if configuredRevision != revision {
                configuredRevision = revision
                balance = Self.capacity
                updated = now
            }
            let elapsed = (now - updated).components
            balance = min(Self.capacity, balance + 2 * (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18))
            updated = now
            if balance >= cost {
                balance -= cost
                return
            }
            try await Task.sleep(for: .seconds((cost - balance) / 2))
        }
    }

    func fetch<Value>(cost: Double = 8, revision: UUID = RegionalAPI.configurationRevision,
                      _ operation: () async throws -> Value) async throws -> Value {
        guard (0...Self.capacity).contains(cost) else {
            throw RegionalAPI.Failure.unsupported("アセット取得のコストが上限を超えています")
        }
        for delay in [2.0, 4.0, 8.0] {
            try await reserve(cost, revision: revision)
            do {
                let value = try await operation()
                try Task.checkCancellation()
                guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }
                return value
            } catch let failure as RegionalAPI.Failure where failure.status == 429 || failure.status == 503 {
                try await Task.sleep(for: .seconds(delay + Double.random(in: 0...0.5)))
            }
        }
        try await reserve(cost, revision: revision)
        let value = try await operation()
        try Task.checkCancellation()
        guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }
        return value
    }
}
