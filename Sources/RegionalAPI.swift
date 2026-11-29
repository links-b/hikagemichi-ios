import Foundation
import Security
import CoreLocation

/// チームの本番 API（EC2 Regional API）。
///
/// **第一候補**。ただし `https://regional-api.test` は私設CAの `.test` ホスト名で、
/// ①クライアント証明書 ②私設ルートCAの信頼 ③DNS 解決 ④送信元IPの許可
/// の4つが揃わないと一切つながらない。会場で揃う保証が無いので、
/// **証明書が無ければ黙って第二候補（Lambda）へ落ちる**のが正しい動き。
///
/// ATS は有効のまま。証明書検証の無効化も `.test` 用の独自 TrustEvaluator も書かない。
enum RegionalAPI {

    /// 差し替え可能にしておく（運営から別ホストを渡されたとき用）
    static var host = "regional-api.test"

    /// Keychain に入れたクライアント識別情報のラベル
    static let identityLabel = "tech.gashin.hikagemichi.regional"

    /// つながらない相手を長く待たない
    static let timeout: TimeInterval = 2.5

    /// 環境プロファイルが扱える直線距離の上限（api.md）
    static let shadeProfileMaxSeparationM: Double = 1500

    // MARK: - 在席確認

    /// 端末に識別情報が入っているか。入っていなければ第二候補へ。
    static var isEnrolled: Bool { identity() != nil }

    /// Keychain から `SecIdentity` を1つ引く。無ければ nil。
    static func identity() -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: identityLabel,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let result = item else { return nil }
        guard CFGetTypeID(result) == SecIdentityGetTypeID() else { return nil }
        return (result as! SecIdentity)
    }

    // MARK: - セッション

    private static var cachedSession: URLSession?
    private static var cachedDelegate: TokyoAPITLS?

    /// mTLS 専用のセッション。識別情報が無ければ nil（＝叩きに行かない）。
    static func session() -> URLSession? {
        if let cachedSession { return cachedSession }
        guard let id = identity() else { return nil }
        let delegate = TokyoAPITLS(host: host, identity: id)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.waitsForConnectivity = false
        let s = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        cachedDelegate = delegate
        cachedSession = s
        return s
    }

    static func resetSession() {
        cachedSession?.invalidateAndCancel()
        cachedSession = nil
        cachedDelegate = nil
    }

    // MARK: - URL 組み立て

    /// api.md の指示どおり、queryItems を入れたあと `percentEncodedQuery` に残った
    /// 生の `+` を `%2B` に直す（サーバ側で空白として読まれるため）。
    static func url(path: String, items: [URLQueryItem]) -> URL? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = path
        c.queryItems = items.isEmpty ? nil : items
        if let q = c.percentEncodedQuery {
            c.percentEncodedQuery = q.replacingOccurrences(of: "+", with: "%2B")
        }
        return c.url
    }

    // MARK: - 失敗の種類

    enum Failure: Error, CustomStringConvertible {
        case notEnrolled
        case transport(String)
        case http(Int, String?)

        var description: String {
            switch self {
            case .notEnrolled: return "クライアント証明書が端末に入っていません"
            case .transport(let m): return "つながりません: \(m)"
            case .http(let code, let body): return "HTTP \(code)\(body.map { "（\($0)）" } ?? "")"
            }
        }
    }

    private struct ErrorBody: Decodable { let error: String }

    /// GET 1本。`503 walking_route_busy` のときだけ、示された遅延のあと1回だけ再試行する。
    private static func get(_ url: URL, retriedOnce: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let session = session() else { throw Failure.notEnrolled }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) }
        catch { throw Failure.transport(error.localizedDescription) }

        guard let http = resp as? HTTPURLResponse else { throw Failure.transport("応答の形が違います") }
        if http.statusCode == 200 { return (data, http) }

        // 本文は普通のエラーだけ JSON。エッジの拒否は形が違うので、読めなくても落ちない。
        let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error

        if http.statusCode == 503, code == "walking_route_busy", !retriedOnce {
            let after = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init) ?? 1
            try? await Task.sleep(nanoseconds: UInt64(min(after, 3) * 1_000_000_000))
            return try await get(url, retriedOnce: true)
        }
        throw Failure.http(http.statusCode, code)
    }

    // MARK: - /v1/snapshots

    struct SnapshotsResponse: Decodable {
        let slots_utc: [String]
        let slot_interval_s: Int?
    }

    /// 使えるスロット一覧（新しい順）。時刻スライダーの目盛りに使う。
    static func snapshots() async throws -> SnapshotsResponse {
        guard let u = url(path: "/v1/snapshots", items: []) else { throw Failure.transport("URL を作れません") }
        let (data, _) = try await get(u)
        return try JSONDecoder().decode(SnapshotsResponse.self, from: data)
    }

    // MARK: - /v1/routes/walking

    struct RouteMetrics: Decodable {
        let sample_count: Int?
        let coverage_fraction: [String: Double]?
        let mean_direct_solar_w_m2: Double?
        let mean_uv_percent: Double?
        let mean_abs_vertical_wind_mm_s: Double?
        /// 日中の有効サンプルのうち、直達日射 50 W/m² 以下だった割合
        let low_direct_sun_fraction: Double?

        /// solar 層の被覆率（この値が低いと、そもそも比べられていない）
        var solarCoverage: Double? { coverage_fraction?["solar"] }
    }

    struct RouteEnvironment: Decodable {
        let slot_utc: String?
        let daylight: Bool?
        let sun_elevation_deg: Double?
        let shortest_distance_m: Double?
        let selected_alternative: Bool?
        let objectives_compared: [String]?
        /// compared / no_daylight / insufficient_data / no_comparable_alternative / sample_budget_exceeded
        let selection_state: String?
        let metrics: RouteMetrics?
        let shortest_metrics: RouteMetrics?

        /// 日陰の割合を画面に出してよいか。`compared` 以外は「比べられなかった」。
        var isComparable: Bool {
            guard selection_state == "compared" else { return false }
            guard let c = metrics?.solarCoverage else { return false }
            return c >= 0.8
        }

        /// 日中か夜か（太陽高度の符号で出し分ける）
        var isDaylight: Bool { daylight ?? ((sun_elevation_deg ?? -1) > 0) }
    }

    struct RouteProperties: Decodable {
        let distance_m: Double?
        let estimated_duration_s: Double?
        let start_snap_m: Double?
        let end_snap_m: Double?
        let environment: RouteEnvironment?
    }

    struct RouteGeometry: Decodable {
        let type: String
        /// GeoJSON なので **経度,緯度** の順
        let coordinates: [[Double]]
    }

    struct RouteFeature: Decodable {
        let geometry: RouteGeometry
        let properties: RouteProperties
    }

    struct WalkingRoute: Decodable {
        let features: [RouteFeature]
        let profile: String?
        let attribution: String?

        var coordinates: [CLLocationCoordinate2D] {
            (features.first?.geometry.coordinates ?? []).compactMap {
                $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil
            }
        }
        var properties: RouteProperties? { features.first?.properties }
    }

    /// 歩行経路1本。`profile=shade` のときだけ slot を付けられる
    /// （`profile=walking` に slot を付けると 400 invalid_walking_profile）。
    static func walkingRoute(from: CLLocationCoordinate2D,
                             to: CLLocationCoordinate2D,
                             profile: String = "shade",
                             slot: String? = nil) async throws -> WalkingRoute {
        func f(_ v: Double) -> String { String(format: "%.6f", v) }
        var items = [
            URLQueryItem(name: "from_lat", value: f(from.latitude)),
            URLQueryItem(name: "from_lon", value: f(from.longitude)),
            URLQueryItem(name: "to_lat", value: f(to.latitude)),
            URLQueryItem(name: "to_lon", value: f(to.longitude)),
            URLQueryItem(name: "profile", value: profile),
        ]
        if profile != "walking", let slot { items.append(URLQueryItem(name: "slot", value: slot)) }
        guard let u = url(path: "/v1/routes/walking", items: items) else {
            throw Failure.transport("URL を作れません")
        }
        let (data, _) = try await get(u)
        return try JSONDecoder().decode(WalkingRoute.self, from: data)
    }

    // MARK: - /v1/samples

    struct Sample: Decodable {
        let coordinate: [Double]        // 経度, 緯度
        let sun_elevation_deg: Double?
        let uv_percent: Int?
        let direct_solar_w_m2: Int?
        let vertical_wind_mm_s: Int?

        /// 直達日射が少ない（＝いわゆる日陰）。api.md の 50 W/m² を境にする。
        var isLowDirectSun: Bool? {
            guard let s = direct_solar_w_m2 else { return nil }
            return s <= 50
        }
        var coordinate2D: CLLocationCoordinate2D? {
            coordinate.count >= 2 ? .init(latitude: coordinate[1], longitude: coordinate[0]) : nil
        }
    }

    struct SamplesResponse: Decodable {
        let slot_utc: String?
        let samples: [Sample]
    }

    /// 1回につき最大16点（api.md）。点の順番は保たれる。
    static let maxSamplesPerRequest = 16

    static func samples(points: [CLLocationCoordinate2D], slot: String? = nil) async throws -> SamplesResponse {
        precondition(points.count <= maxSamplesPerRequest)
        let joined = points
            .map { String(format: "%.6f,%.6f", $0.longitude, $0.latitude) }   // 経度,緯度
            .joined(separator: ";")
        var items = [URLQueryItem(name: "points", value: joined)]
        if let slot { items.append(URLQueryItem(name: "slot", value: slot)) }
        guard let u = url(path: "/v1/samples", items: items) else { throw Failure.transport("URL を作れません") }
        let (data, _) = try await get(u)
        return try JSONDecoder().decode(SamplesResponse.self, from: data)
    }

    // MARK: - /v1/places/search

    struct Place: Decodable {
        let name: String?
        let lat: Double?
        let lon: Double?
    }
    struct PlacesResponse: Decodable { let places: [Place]? ; let results: [Place]? }

    static func searchPlaces(_ q: String, limit: Int = 8,
                             near: CLLocationCoordinate2D? = nil) async throws -> [Place] {
        var items = [URLQueryItem(name: "q", value: q),
                     URLQueryItem(name: "limit", value: String(limit))]
        if let near {
            items.append(URLQueryItem(name: "lat", value: String(format: "%.5f", near.latitude)))
            items.append(URLQueryItem(name: "lon", value: String(format: "%.5f", near.longitude)))
        }
        guard let u = url(path: "/v1/places/search", items: items) else { throw Failure.transport("URL を作れません") }
        let (data, _) = try await get(u)
        let r = try JSONDecoder().decode(PlacesResponse.self, from: data)
        return r.places ?? r.results ?? []
    }

    // MARK: - スロット

    /// `YYYYMMDDTHHMMSSZ`（UTC・:00 か :30 に丸める）
    static func slotString(for date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let minute = (c.minute ?? 0) < 30 ? 0 : 30
        return String(format: "%04d%02d%02dT%02d%02d00Z",
                      c.year ?? 2026, c.month ?? 1, c.day ?? 1, c.hour ?? 0, minute)
    }
}

/// api.md の実装例そのまま。クライアント証明書のチャレンジにだけ答え、
/// ホスト名が違う／一度失敗していたら打ち切る。リダイレクトは拒否。
final class TokyoAPITLS: NSObject, URLSessionTaskDelegate {
    private let host: String
    private let identity: SecIdentity

    init(host: String, identity: SecIdentity) {
        self.host = host
        self.identity = identity
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodClientCertificate else {
            // サーバ信頼はプラットフォーム任せ（ルートCAは端末側に入れる前提）
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard space.host.caseInsensitiveCompare(host) == .orderedSame,
              challenge.previousFailureCount == 0 else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential,
                          URLCredential(identity: identity, certificates: nil, persistence: .forSession))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
