import Foundation

extension RegionalAPI {
    enum ExploreJobStatus: String, Decodable {
        case submitting, queued, running

        var message: String {
            switch self {
            case .submitting: return "周回探索を受け付けています…"
            case .queued: return "周回探索の順番を待っています…"
            case .running: return "周回ルートを探索中…"
            }
        }
    }

    /// 同じ request_id で POST を再試行しても、周回探索は一度だけ起動される。
    static func runLoopJob(items: [URLQueryItem],
                           onProgress: (@MainActor (ExploreJobStatus) -> Void)?) async throws -> WalkingRoute {
        let id = UUID().uuidString.lowercased()
        let path = "/v1/routes/walking/explore/jobs"
        guard let session = session() else { throw Failure.notEnrolled }
        guard let submit = url(path: path, items: items + [URLQueryItem(name: "request_id", value: id)]),
              var statusComponents = URLComponents(url: submit, resolvingAgainstBaseURL: false) else {
            throw Failure.unsupported("周回探索のリクエストを作れません")
        }
        statusComponents.queryItems = [URLQueryItem(name: "id", value: id)]
        guard let status = statusComponents.url else {
            throw Failure.unsupported("周回探索の状態確認先を作れません")
        }

        let job = LoopJob(id: id, session: session, submissionURL: submit, statusURL: status)
        return try await job.run(onProgress: onProgress)
    }

    private struct LoopJob {
        private struct Pending: Decodable {
            let id: String
            let status: ExploreJobStatus
        }

        private struct JobError: Decodable {
            let error: String?
            let status: String?
        }

        let id: String
        let session: URLSession
        let submissionURL: URL
        let statusURL: URL

        func run(onProgress: (@MainActor (ExploreJobStatus) -> Void)?) async throws -> WalkingRoute {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(180)
            var method = "POST"
            var destination = submissionURL
            var retryDelay: Double = 1
            var submitted = false
            var finished = false
            var recoveredMissingJob = false
            defer {
                if submitted, !finished {
                    // 親タスクは中断済みでも、サーバーには同じジョブ ID で取り消しを送る。
                    Task.detached(priority: .utility) { await cancel() }
                }
            }
            await onProgress?(.submitting)

            while clock.now < deadline {
                try Task.checkCancellation()
                submitted = true
                let payload: Data
                let response: URLResponse
                do {
                    (payload, response) = try await session.data(for: request(destination, method: method))
                } catch {
                    try Task.checkCancellation()
                    guard Self.isTransient(error) else { throw classify(error) }
                    try await clock.sleep(until: min(deadline, clock.now + .seconds(retryDelay)))
                    retryDelay = min(retryDelay * 2, 8)
                    continue
                }
                guard let http = response as? HTTPURLResponse else {
                    throw Failure.malformed("周回探索の応答が HTTP ではありません")
                }

                switch http.statusCode {
                case 200:
                    finished = true
                    guard let route = try? JSONDecoder().decode(WalkingRoute.self, from: payload),
                          route.mode == "loop" else {
                        throw Failure.malformed("周回探索の結果を読み取れません")
                    }
                    return route
                case 202:
                    guard let pending = try? JSONDecoder().decode(Pending.self, from: payload),
                          pending.id.lowercased() == id, pending.status != .submitting else {
                        throw Failure.malformed("周回探索のジョブ状態を読み取れません")
                    }
                    method = "GET"
                    destination = statusURL
                    retryDelay = 1
                    await onProgress?(pending.status)
                    try await clock.sleep(until: min(deadline, clock.now + .seconds(retryAfter(http) ?? 1)))
                default:
                    let body = try? JSONDecoder().decode(JobError.self, from: payload)
                    if method == "GET", http.statusCode == 404, body?.error == "route_job_not_found",
                       !recoveredMissingJob {
                        // AWS can lose the job on a restart or when the source IP changes.
                        // The same ID also reconnects to an existing request when possible.
                        recoveredMissingJob = true
                        method = "POST"
                        destination = submissionURL
                        await onProgress?(.submitting)
                        continue
                    }
                    if body?.status != "failed", [429, 503].contains(http.statusCode) {
                        let seconds = max(retryDelay, retryAfter(http) ?? 1)
                        try await clock.sleep(until: min(deadline, clock.now + .seconds(seconds)))
                        retryDelay = min(retryDelay * 2, 8)
                        continue
                    }
                    finished = true
                    throw Failure.http(http.statusCode, body?.error)
                }
            }
            try Task.checkCancellation()
            throw Failure.unsupported("周回探索の待ち時間を超えました。距離や出発地を調整してお試しください")
        }

        private func request(_ url: URL, method: String) -> URLRequest {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.httpMethod = method
            return request
        }

        private func retryAfter(_ response: HTTPURLResponse) -> Double? {
            guard let raw = response.value(forHTTPHeaderField: "Retry-After"),
                  let seconds = Double(raw), seconds.isFinite, seconds >= 0 else { return nil }
            return min(180, max(1, seconds))
        }

        private static func isTransient(_ error: Error) -> Bool {
            guard let error = error as? URLError else { return false }
            switch error.code {
            case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost: return true
            default: return false
            }
        }

        private func cancel() async {
            for attempt in 0..<3 {
                var wait = 1.0
                do {
                    var cancellation = request(statusURL, method: "DELETE")
                    cancellation.timeoutInterval = 5
                    let (_, response) = try await session.data(for: cancellation)
                    guard let http = response as? HTTPURLResponse,
                          [429, 503].contains(http.statusCode) else { return }
                    wait = min(10, retryAfter(http) ?? 1)
                } catch {
                    guard Self.isTransient(error) else { return }
                }
                if attempt < 2 { try? await Task.sleep(for: .seconds(wait)) }
            }
        }
    }
}
