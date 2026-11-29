import Foundation

/// Applies the server's Retry-After to visible asset requests across both map views.
actor RegionalAssetBudget {
    static let shared = RegionalAssetBudget()

    private let clock = ContinuousClock()
    private var cooldown: (revision: UUID, deadline: ContinuousClock.Instant, error: RegionalAPI.AssetThrottled)?

    func fetch<Value>(revision: UUID = RegionalAPI.configurationRevision,
                      _ operation: () async throws -> Value) async throws -> Value {
        let expiresAt = clock.now.advanced(by: .seconds(60))
        var lastThrottle: RegionalAPI.AssetThrottled?
        var jitter = Duration.zero
        while true {
            try Task.checkCancellation()
            guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }
            let now = clock.now
            if let lastThrottle, now >= expiresAt { throw lastThrottle }
            if let cooldown, cooldown.revision == revision {
                let nextAttempt = cooldown.deadline.advanced(by: jitter)
                if nextAttempt > now {
                    guard now < expiresAt else { throw cooldown.error }
                    try await clock.sleep(until: min(nextAttempt, expiresAt))
                    continue
                }
            }
            do {
                let value = try await operation()
                try Task.checkCancellation()
                guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }
                return value
            } catch let throttle as RegionalAPI.AssetThrottled {
                guard RegionalAPI.configurationRevision == revision else { throw CancellationError() }
                let deadline = clock.now.advanced(by: .seconds(throttle.retryAfter))
                // Preserve a longer wait sent by another asset request.
                if cooldown.map({ $0.revision != revision || $0.deadline < deadline }) ?? true {
                    cooldown = (revision, deadline, throttle)
                }
                lastThrottle = throttle
                jitter = .milliseconds(Int.random(in: 10...150))
            }
        }
    }
}
