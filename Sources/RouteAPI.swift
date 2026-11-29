import Foundation
import CoreLocation

/// 2点間の「最短ルート」と「日陰ルート」を並べて返す API（`/v1/route`）。
///
/// これがこのアプリの本体。コース4本の提案だけだと**比べる相手がいない**ので、
/// 「A→B を、あと何分かけるとどれだけ日なたを減らせるか」を主役にする。
/// 数字は距離ではなく**分**で見せる（徒歩 時速4km＝66.7m/分）。
enum RouteAPI {

    /// 1本の経路
    struct Leg: Decodable {
        let distance_m: Double
        let minutes: Double
        let sun_distance_m: Double?
        let shade_ratio: Double?
        let polyline: [[Double]]
        let shade_points: [ShadePoint]?

        var coordinates: [CLLocationCoordinate2D] {
            polyline.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
        }
    }

    struct Comparison: Decodable {
        let extra_distance_m: Double?
        let extra_minutes: Double?
        let sun_reduction_percent: Double?
        let sun_distance_saved_m: Double?
        let same_route: Bool?
        /// 画面に大きく出す1行。サーバが作った文字列をそのまま使う（言い換えない）
        let headline: String?
    }

    struct Point: Decodable { let lat: Double; let lon: Double }

    struct Response: Decodable {
        let daylight: Bool?
        let shortest: Leg?
        let shady: Leg?
        let comparison: Comparison?
        let walk_speed_m_per_min: Double?
        let sun: CoursesResponse.Sun?
        let from: Point?
        let to: Point?
        let graph_source: String?
        let buildings_source: String?
        let buildings_count: Int?
        let attribution: String?
        /// 400 のときだけ日本語で入る
        let error: String?
    }

    enum Failure: LocalizedError {
        case server(String)
        case unreachable(String)
        var errorDescription: String? {
            switch self {
            case .server(let m):      return m
            case .unreachable(let m): return m
            }
        }
    }

    static func url(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, at date: Date?) -> URL {
        var str = API.base.absoluteString + "/v1/route"
        str += String(format: "?from=%.6f,%.6f&to=%.6f,%.6f",
                      from.latitude, from.longitude, to.latitude, to.longitude)
        if let date {
            // 素の "+" はサーバ側で空白になって 400 になる。ここだけ自分で %2B にする。
            let at = API.jst.string(from: date).replacingOccurrences(of: "+", with: "%2B")
            str += "&at=" + at
        }
        return URL(string: str) ?? API.base
    }

    /// 応答は約 0.9 秒。待てないほどではないので、タイムアウトは少し長めに取る。
    static let timeout: TimeInterval = 8

    static func fetch(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                      at date: Date?) async throws -> Response {
        var req = URLRequest(url: url(from: from, to: to, at: date))
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code != 200 {
                throw Failure.server(decoded.error ?? "サーバが \(code) を返しました")
            }
            return decoded
        } catch let e as Failure {
            throw e
        } catch {
            throw Failure.unreachable("経路を取りに行けませんでした（\(error.localizedDescription)）")
        }
    }
}
