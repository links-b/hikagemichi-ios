import Foundation

/// 本番 API の置き場所。差し替えはここ1箇所。
enum API {
    /// AWS Lambda Function URL（ap-northeast-1）。
    static let base = URL(string: "https://2xcwu4bzogooc45evuqbh2yweq0obscl.lambda-url.ap-northeast-1.on.aws")!

    /// これを超えたら待たずに同梱データで描く。オフラインでも必ず動く。
    static let timeout: TimeInterval = 2.0

    static func coursesURL(lat: Double, lon: Double, at date: Date?) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("/v1/courses"),
                              resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "lat", value: String(format: "%.6f", lat)),
                     URLQueryItem(name: "lon", value: String(format: "%.6f", lon))]
        c.queryItems = items
        guard var str = c.url?.absoluteString else { return base }
        if let date {
            // URLComponents は "+" を素通しするが、サーバ側では空白になって 400 になる。
            // ここだけは自分で %2B にする。
            let at = jst.string(from: date).replacingOccurrences(of: "+", with: "%2B")
            str += "&at=" + at
        }
        return URL(string: str) ?? base
    }

    static let jst: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "Asia/Tokyo")
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

/// /v1/courses の応答
struct CoursesResponse: Decodable {
    struct Sun: Decodable {
        let elevation_deg: Double
        let azimuth_deg: Double
        let daylight: Bool
    }
    let generated_at: String?
    let requested_at_jst: String?
    let sun: Sun?
    let attribution: String?
    let courses: [Course]
}
