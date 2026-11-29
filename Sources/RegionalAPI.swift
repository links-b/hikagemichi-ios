import Foundation
import Security
import CoreLocation

/// AWS Regional API の認証・通信・ワイヤ形式のデコード。
/// GeoJSON の座標順は [経度, 緯度]。歩行 profile には slot を付けない。
enum RegionalAPI {

    // MARK: - ホスト名（設定から上書きできる）

    private static let hostKey = "regional.host"

    static let defaultHost = "tokyo-r-edge-b2tcobqhljfo-2137223389.ap-northeast-1.elb.amazonaws.com"

    /// 設定画面から差し替えられる。
    ///
    /// **ホストを変えてもサーバ証明書の検証は緩めない**。名前が合わない証明書なら
    /// つながらないのが正しい（iOS には curl の `--connect-to` に当たる仕組みが無いので、
    /// DNS か 証明書の SAN のどちらかを先方に用意してもらう必要がある）。
    static var host: String {
        get {
            let v = (UserDefaults.standard.string(forKey: hostKey) ?? "").trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? defaultHost : v
        }
        set {
            let v = newValue.trimmingCharacters(in: .whitespaces)
            if v.isEmpty || v == defaultHost {
                UserDefaults.standard.removeObject(forKey: hostKey)
            } else {
                UserDefaults.standard.set(v, forKey: hostKey)
            }
            resetSession()
        }
    }

    /// Keychain に入れたクライアント識別情報のラベル
    static let identityLabel = "tech.gashin.hikagemichi.regional"

    /// つながらない相手を長く待たない（軽いエンドポイント用）
    static let timeout: TimeInterval = 2.5
    /// 重いエンドポイント用。**実測で explore は 2.4 秒かかる**ので、2.5 秒だと
    /// 成功するはずの応答を自分で切ってしまう（実際に `The request timed out` を踏んだ）。
    /// 環境プロファイルの経路（サンプリングが入る）と explore はこちら。
    static let slowTimeout: TimeInterval = 10

    // MARK: - 在席確認

    /// クライアント証明書が登録されているか。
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
    private static let sessionLock = NSLock()
    private static var revision = UUID()

    static var configurationRevision: UUID {
        sessionLock.lock(); defer { sessionLock.unlock() }
        return revision
    }

    /// mTLS 専用のセッション。識別情報が無ければ nil（＝叩きに行かない）。
    static func session() -> URLSession? {
        sessionLock.lock(); defer { sessionLock.unlock() }
        if let cachedSession { return cachedSession }
        guard let id = identity() else { return nil }
        let delegate = TokyoAPITLS(host: host, identity: id)
        let config = URLSessionConfiguration.ephemeral
        // セッションの上限はリクエスト単位の指定より優先されるので、重い方に合わせる
        config.timeoutIntervalForRequest = slowTimeout
        config.timeoutIntervalForResource = slowTimeout * 2
        config.waitsForConnectivity = false
        // **TLS 1.3 だとクライアント証明書を聞かれない**（2026-11-29 実測）。
        // TLS 1.3 は CertificateRequest をサーバ証明書より先に読むので、CFNetwork は
        // `NSURLAuthenticationMethodClientCertificate` の challenge を出さないまま
        // 空の証明書を送り、サーバから fatal alert（-9802）で切られる。
        // 画面には「TLS エラー」としか出ないので原因が見えない。1.2 に落とすと
        // ちゃんと聞いてくるので mTLS が通る。
        config.tlsMaximumSupportedProtocolVersion = .TLSv12
        config.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 0, directory: nil)
        let s = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        cachedDelegate = delegate
        cachedSession = s
        return s
    }

    static func resetSession() {
        sessionLock.lock(); defer { sessionLock.unlock() }
        cachedSession?.invalidateAndCancel()
        cachedSession = nil
        cachedDelegate = nil
        revision = UUID()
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
        guard let u = c.url else { return nil }
        // リクエストターゲットは 768 バイトまで（api.md）。超えると 414。
        let target = u.path + (u.query.map { "?" + $0 } ?? "")
        guard target.utf8.count <= 768 else { return nil }
        return u
    }

    /// 座標は dot-decimal（指数表記は拒否される）。6桁でメートル級。
    static func deg(_ v: Double) -> String { String(format: "%.6f", v) }

    // MARK: - 失敗の種類

    enum Failure: Error, LocalizedError, CustomStringConvertible {
        case notEnrolled
        /// サーバ証明書が信頼されていない（ルートCAが OS に入っていない等）
        case serverTrust(String)
        /// そこまで届かない（TCP が張れない・時間切れ・圏外）
        case cannotConnect(String)
        case transport(String)
        /// HTTP ステータスと、本文が `{"error":"..."}` だった時のコード
        case http(Int, String?)
        /// 中身が期待と違う（Content-Type・長さ・ヘッダ）
        case malformed(String)
        /// 入力がこの API の制約に合っていない（叩きに行く前に落とす）
        case unsupported(String)

        var description: String {
            switch self {
            case .notEnrolled:
                // 同梱の .p12 が開けないとここに落ちる。利用者には「TLS が…」でなく
                // 原因そのものを出す（2026-11-29 に、これが TLS エラーに見えて30分溶けた）
                return "クライアント証明書を読み込めませんでした（アプリ同梱の証明書が壊れています。配信し直しが要ります）"
            case .serverTrust(let m):
                return "サーバ証明書が信頼されていません（ルートCAを構成プロファイルで入れてください）: \(m)"
            case .cannotConnect(let m):
                return "接続できません（送信元IPの許可・回線・ホスト名を確認）: \(m)"
            case .transport(let m):   return "通信が切られました（クライアント証明書で弾かれた可能性）: \(m)"
            case .http(let c, let b): return "HTTP \(c)\(b.map { "（\($0)）" } ?? "")"
            case .malformed(let m):   return "応答の形が違います: \(m)"
            case .unsupported(let m): return m
            }
        }
        var errorDescription: String? { description }

        /// `{"error":"..."}` のコード（あれば）
        var code: String? { if case .http(_, let b) = self { return b }; return nil }
        var status: Int? { if case .http(let c, _) = self { return c }; return nil }
    }

    static func message(for error: Error) -> String {
        if let throttle = error as? AssetThrottled { return throttle.localizedDescription }
        return (error as? Failure ?? classify(error)).description
    }

    static func slotLabel(_ slot: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        guard let date = formatter.date(from: slot) else { return slot }
        formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
        formatter.dateFormat = "M/d HH:mm 'JST'"
        return formatter.string(from: date)
    }

    private struct ErrorBody: Decodable { let error: String }

    struct AssetThrottled: LocalizedError {
        let retryAfter: Double
        var errorDescription: String? { "アセット配信が混み合っています" }
    }

    // MARK: - GET 1本（リトライはここだけ）

    /// 最大3回（初回＋2回）。`Retry-After` を見てから指数バックオフ＋ジッタ。
    /// `429` / `503` だけ再試行する。`4xx` は入力の問題なのでそのまま返す。
    private static let maxAttempts = 3
    private static let assetPaths: Set<String> = [
        "/v1/osm/tiles", "/v1/osm/tile",
        "/v1/plateau/tiles", "/v1/plateau/mesh", "/v1/plateau/buildings",
        "/v1/lighting/slots", "/v1/lighting/tiles", "/v1/lighting/mesh", "/v1/lighting/texture"
    ]

    static func getRaw(_ url: URL, timeout: TimeInterval = RegionalAPI.timeout,
                       cachePolicy: URLRequest.CachePolicy = .reloadIgnoringLocalCacheData)
        async throws -> (Data, HTTPURLResponse) {
        guard let session = session() else { throw Failure.notEnrolled }
        var attempt = 0
        while true {
            try Task.checkCancellation()
            attempt += 1
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = timeout
            req.cachePolicy = cachePolicy

            let data: Data, resp: URLResponse
            do { (data, resp) = try await session.data(for: req) }
            catch {
                // TLS の失敗は HTTP 応答を持たない。**理由を区別して返す**
                // （「つながりません」の一言で終わらせない）。
                throw classify(error)
            }
            guard let http = resp as? HTTPURLResponse else { throw Failure.malformed("HTTP ではありません") }

            if http.statusCode == 200 || http.statusCode == 204 || http.statusCode == 304 {
                return (data, http)
            }

            // 本文は普通のエラーだけ JSON。エッジの拒否は形が違うので、読めなくても落ちない。
            let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            let after = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                .flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            if (http.statusCode == 429 && (code == "asset_budget_exhausted"
                    || (after != nil && assetPaths.contains(url.path))))
                || (http.statusCode == 503 && code == "asset_delivery_busy") {
                throw AssetThrottled(retryAfter: min(60, after ?? 1))
            }

            // Expensive requests may already have spent credits before this error.
            // Their callers wait for a refill instead of immediately spending again.
            let retriable = (http.statusCode == 429 && code != "request_budget_exhausted") || http.statusCode == 503
            if retriable, attempt < maxAttempts {
                // Retry-After が無ければ 0.4s → 0.8s の指数、どちらにもジッタを足す
                let base = after ?? (0.4 * pow(2, Double(attempt - 1)))
                let wait = min(base, 3) + Double.random(in: 0...0.25)
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                continue
            }
            throw Failure.http(http.statusCode, code)
        }
    }

    /// `URLError` を「どの段で失敗したか」に振り分ける。
    /// 2026-11-29 の実測では、TCP とサーバ証明書は通り、**クライアント証明書だけが無い**
    /// 状態だとサーバがハンドシェイクを切る（＝`.transport`＝「弾かれた可能性」に出る）。
    static func classify(_ error: Error) -> Failure {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain else { return .transport(e.localizedDescription) }
        switch e.code {
        case NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired:
            if e.code == NSURLErrorClientCertificateRejected || e.code == NSURLErrorClientCertificateRequired {
                return .transport("クライアント証明書が要求されたか、拒否されました（\(e.code)）")
            }
            return .serverTrust(e.localizedDescription)
        case NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorNotConnectedToInternet,
             NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return .cannotConnect(e.localizedDescription)
        default:
            return .transport(e.localizedDescription)
        }
    }

    /// いまどの段で動いているか（設定画面に出す）
    static var stageLabel: String {
        isEnrolled ? "チームAPI（mTLS）" : "クライアント証明書が未登録"
    }

    /// JSON を取る。**Content-Type を見てから復号する**（生ラスタや protobuf を
    /// JSON として読もうとして意味不明な例外になるのを防ぐ）。
    static func getJSON<T: Decodable>(_ type: T.Type, path: String, items: [URLQueryItem],
                                      timeout: TimeInterval = RegionalAPI.timeout) async throws -> T {
        guard let u = url(path: path, items: items) else { throw Failure.unsupported("URL が長すぎます（768バイト上限）") }
        let (data, http) = try await getRaw(u, timeout: timeout)
        if http.statusCode == 204 { throw Failure.malformed("204（中身なし）") }
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard ct.contains("json") else { throw Failure.malformed("Content-Type が \(ct.isEmpty ? "不明" : ct)") }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw Failure.malformed("JSON を読めません（\(error)）") }
    }

    // MARK: - /v1/grid

    struct Grid: Decodable {
        let crs: String?
        let geographic_crs: String?
        let geographic_axis_order: [String]?
        let projection: String?
        let projection_origin_wgs84: [Double]?
        let earth_radius_m: Double?
        let projected_radius_m: Double?
        let local_axes: [String]?
        let origin_m: [Double]?
        let cell_m: Double?
        let raster_shape: [Int]?
        let cell_registration: String?
        let bounds_wgs84: [Double]?
        let slot_interval_s: Int?
    }

    /// ラスタの約束事だけを読む（スナップショットを読み込まない）。
    static func grid() async throws -> Grid {
        try await getJSON(Grid.self, path: "/v1/grid", items: [])
    }

    // MARK: - /v1/snapshots, /v1/snapshot

    struct LayerSpec: Decodable {
        let dtype: String?
        let bytes_per_cell: Int?
        let units: String?
        let nodata: Int?
    }

    struct SnapshotsResponse: Decodable {
        let format: String?
        let cell_m: Double?
        let origin_m: [Double]?
        let raster_shape: [Int]?
        let crs: String?
        let slot_interval_s: Int?
        let layers: [String: LayerSpec]?
        let slots_utc: [String]

        /// 新しい順に並んでいる（api.md）。先頭が最新。
        var latest: String? { slots_utc.first }
    }

    /// 使えるスロット一覧（新しい順・48本）。**比較は必ず同じスロットで**。
    static func snapshots() async throws -> SnapshotsResponse {
        try await getJSON(SnapshotsResponse.self, path: "/v1/snapshots", items: [])
    }

    struct SnapshotProvenance: Decodable {
        let slot_utc: String?
        let timestamp_utc: String?
        let source: String?
        /// true=衛星の雲が入った / false=代替 / null=記録が無い（古いもの）。3値を潰さない
        let satellite_cloud: Bool?
        let wind_model: WindModel?
        struct WindModel: Decodable { let method: String? }
    }

    /// 1スロットの出どころ。無い・期限切れは `404 snapshot_unavailable`。
    static func snapshot(slot: String) async throws -> SnapshotProvenance {
        try await getJSON(SnapshotProvenance.self, path: "/v1/snapshot",
                          items: [URLQueryItem(name: "slot", value: slot)])
    }

    // MARK: - /v1/samples

    struct Sample: Decodable {
        let coordinate: [Double]            // **経度, 緯度**
        let cell_center_wgs84: [Double]?
        let row: Int?
        let col: Int?
        let sun_elevation_deg: Double?
        let uv_percent: Int?
        let direct_solar_w_m2: Int?
        let vertical_wind_mm_s: Int?

        /// 直達日射が少ない（＝いわゆる日陰）。api.md の 50 W/m² を境にする。
        /// **null（測れていない）と 0（測れて日陰）は別物**なので nil を返す。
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
        let cell_m: Double?
        let samples: [Sample]
    }

    /// 1回につき 1〜16 点（api.md）。点の順番は保たれる。
    static let maxSamplesPerRequest = 16

    static func samples(points: [CLLocationCoordinate2D], slot: String? = nil) async throws -> SamplesResponse {
        guard (1...maxSamplesPerRequest).contains(points.count) else {
            throw Failure.unsupported("1回に渡せるのは 1〜16 点です（\(points.count) 点）")
        }
        // **経度,緯度** を `;` 区切り。素の値を URLQueryItem に渡してエンコードは任せる。
        let joined = points.map { "\(deg($0.longitude)),\(deg($0.latitude))" }.joined(separator: ";")
        var items = [URLQueryItem(name: "points", value: joined)]
        if let slot { items.append(URLQueryItem(name: "slot", value: slot)) }
        return try await getJSON(SamplesResponse.self, path: "/v1/samples", items: items)
    }

    // MARK: - /v1/region（zstd の生ラスタ）

    enum Layer: String, CaseIterable {
        case uv, solar, wind
        /// 1セルのバイト数（`X-Raster-Dtype` と突き合わせる）
        var bytesPerCell: Int { self == .uv ? 1 : 2 }
        var nodata: Int { self == .uv ? 255 : -32768 }
        var units: String { self == .uv ? "%" : (self == .solar ? "W/m²" : "mm/s") }
    }

    /// 復号してセルの値まで読んだ矩形。`nil` は欠測（0 と混ぜない）。
    struct Raster {
        let slot: String?
        let layer: Layer
        let row: Int
        let col: Int
        let height: Int
        let width: Int
        let nodata: Int
        let windModel: String?
        /// 北→南、各行は西→東。欠測は nil
        let values: [Int?]

        func value(row r: Int, col c: Int) -> Int? {
            guard r >= 0, r < height, c >= 0, c < width else { return nil }
            return values[r * width + c]
        }
    }

    /// 各軸 1,024 セルまで、復号後 2MiB まで、source block は 24 まで（api.md）。
    static let maxRegionSide = 1024
    static let maxRegionDecodedBytes = 2 * 1024 * 1024

    /// 矩形を1枚読む。`row`/`col` 指定と `lat`/`lon` 中心指定のどちらか。
    ///
    /// 罠: 本文は `application/zstd` の1フレーム。**ヘッダで長さを確かめてから復号する**
    /// （先に展開すると、JSON のエラー本文や壊れた本文で巨大な確保をしに行く）。
    static func region(slot: String?, layer: Layer, height: Int, width: Int,
                       row: Int? = nil, col: Int? = nil,
                       center: CLLocationCoordinate2D? = nil) async throws -> Raster {
        guard height > 0, width > 0, height <= maxRegionSide, width <= maxRegionSide else {
            throw Failure.unsupported("矩形は各軸 1〜1024 セルです")
        }
        guard height * width * layer.bytesPerCell <= maxRegionDecodedBytes else {
            throw Failure.unsupported("復号後 2MiB を超えます（小さく割ってください）")
        }
        var items = [URLQueryItem(name: "layer", value: layer.rawValue),
                     URLQueryItem(name: "height", value: String(height)),
                     URLQueryItem(name: "width", value: String(width))]
        if let slot { items.append(URLQueryItem(name: "slot", value: slot)) }
        if let row, let col {
            items.append(URLQueryItem(name: "row", value: String(row)))
            items.append(URLQueryItem(name: "col", value: String(col)))
        } else if let center {
            items.append(URLQueryItem(name: "lat", value: deg(center.latitude)))
            items.append(URLQueryItem(name: "lon", value: deg(center.longitude)))
        } else {
            throw Failure.unsupported("row/col か lat/lon のどちらかが必要です")
        }

        guard let u = url(path: "/v1/region", items: items) else {
            throw Failure.unsupported("URL が長すぎます")
        }
        let (body, http) = try await getRaw(u)

        // 1. Content-Type を先に見る（JSON のエラーを zstd として展開しない）
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard ct.contains("zstd") else {
            let code = (try? JSONDecoder().decode(ErrorBody.self, from: body))?.error
            throw Failure.malformed("Content-Type が \(ct.isEmpty ? "不明" : ct)\(code.map { "・\($0)" } ?? "")")
        }
        // 2. ヘッダは case-insensitive に読む（URLSession は正規化してくれるが、明示しておく）
        func h(_ k: String) -> String? { http.value(forHTTPHeaderField: k) }
        guard let hh = h("X-Raster-Height").flatMap(Int.init),
              let ww = h("X-Raster-Width").flatMap(Int.init),
              let rr = h("X-Raster-Row").flatMap(Int.init),
              let cc = h("X-Raster-Col").flatMap(Int.init) else {
            throw Failure.malformed("X-Raster-* ヘッダが足りません")
        }
        let dtype = h("X-Raster-Dtype") ?? ""
        let bytesPerCell: Int
        switch dtype {
        case "|u1": bytesPerCell = 1
        case "<i2": bytesPerCell = 2
        default:    bytesPerCell = layer.bytesPerCell   // ヘッダが無い古い応答の保険
        }
        // 3. 許される復号後の長さを**確かめてから**展開する
        let expected = hh * ww * bytesPerCell
        guard hh > 0, ww > 0, expected > 0, expected <= maxRegionDecodedBytes else {
            throw Failure.malformed("ヘッダの寸法がおかしい（\(hh)x\(ww)x\(bytesPerCell)）")
        }
        let raw = try Zstd.decompress(body, expectedBytes: expected)
        guard raw.count == expected else {
            throw Failure.malformed("復号後 \(raw.count) バイト（期待 \(expected)）")
        }

        let nodata = h("X-Raster-Nodata").flatMap(Int.init) ?? layer.nodata
        var values = [Int?](repeating: nil, count: hh * ww)
        raw.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            if bytesPerCell == 1 {
                for i in 0..<(hh * ww) {
                    let v = Int(buf[i])
                    values[i] = (v == nodata) ? nil : v
                }
            } else {
                // 符号つき little-endian。整列を当てにしないで1バイトずつ組む（api.md の例と同じ）
                for i in 0..<(hh * ww) {
                    let lo = UInt16(buf[2 * i]), hi = UInt16(buf[2 * i + 1])
                    let v = Int(Int16(bitPattern: lo | (hi << 8)))
                    values[i] = (v == nodata) ? nil : v
                }
            }
        }
        return Raster(slot: h("X-Raster-Slot"), layer: layer, row: rr, col: cc,
                      height: hh, width: ww, nodata: nodata,
                      windModel: h("X-Raster-Wind-Model"), values: values)
    }

    // MARK: - /v1/places/search

    /// GeoJSON の FeatureCollection（`application/geo+json`）
    private struct PlacesGeoJSON: Decodable {
        struct Geometry: Decodable { let coordinates: [Double]? }   // **経度, 緯度**
        struct Props: Decodable {
            let name: String?
            let category: String?
            let place_id: String?
            let place_type: String?
            let address: String?
            let categories: [String]?
            let distance_m: Double?
        }
        struct Feature: Decodable {
            let geometry: Geometry?
            let properties: Props?
        }
        let features: [Feature]?
        let search_center: [Double]?
        let attribution: String?
    }

    struct PlaceSearchResult {
        let places: [PlaceHit]
        let attribution: String?
    }

    /// 場所の検索。`q` は 2〜80 文字、`limit` は 1〜20。
    /// `lat`/`lon` は**両方そろえて**渡す（片方だけだと効かない）。
    static func searchPlaces(_ q: String, limit: Int = 8,
                             near: CLLocationCoordinate2D? = nil) async throws -> PlaceSearchResult {
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 80 else {
            throw Failure.unsupported("検索語は 2〜80 文字です")
        }
        var items = [URLQueryItem(name: "q", value: trimmed),
                     URLQueryItem(name: "limit", value: String(min(max(limit, 1), 20)))]
        if let near {
            items.append(URLQueryItem(name: "lat", value: deg(near.latitude)))
            items.append(URLQueryItem(name: "lon", value: deg(near.longitude)))
        }
        let r = try await getJSON(PlacesGeoJSON.self, path: "/v1/places/search", items: items)
        let places: [PlaceHit] = (r.features ?? []).compactMap { f in
            guard let c = f.geometry?.coordinates, c.count >= 2 else { return nil }
            let coord = CLLocationCoordinate2D(latitude: c[1], longitude: c[0])   // 緯度は [1]
            guard CLLocationCoordinate2DIsValid(coord) else { return nil }
            return PlaceHit(name: f.properties?.name ?? "（名前なし）",
                            kind: f.properties?.category ?? f.properties?.place_type ?? "",
                            facility: f.properties?.address,
                            coordinate: coord, distanceM: f.properties?.distance_m)
        }
        return PlaceSearchResult(places: places, attribution: r.attribution)
    }

    // MARK: - /v1/routes/walking

    struct RouteMetrics: Decodable {
        let sample_count: Int?
        let coverage_fraction: [String: Double]?
        let mean_direct_solar_w_m2: Double?
        /// 実物のキーは `mean_relative_uv_percent`（2026-11-29 に実機で確認）。
        /// api.md の本文は「mean relative UV」と書いてあるだけでキー名が無いので、
        /// 旧名 `mean_uv_percent` も残して両方見る（**片方しか見ないと黙って nil になる**）。
        let mean_relative_uv_percent: Double?
        let mean_uv_percent: Double?
        let mean_vertical_wind_mm_s: Double?
        /// 実物のキーは `mean_absolute_vertical_wind_mm_s`
        let mean_absolute_vertical_wind_mm_s: Double?
        let mean_abs_vertical_wind_mm_s: Double?
        /// 日中の有効サンプルのうち、直達日射 50 W/m² 以下だった割合
        let low_direct_sun_fraction: Double?

        /// solar 層の被覆率（この値が低いと、そもそも比べられていない）
        var solarCoverage: Double? { coverage_fraction?["solar"] }
        var windCoverage: Double? { coverage_fraction?["wind"] }
        var uvPercent: Double? { mean_relative_uv_percent ?? mean_uv_percent }
        var absWind: Double? { mean_absolute_vertical_wind_mm_s ?? mean_abs_vertical_wind_mm_s }
    }

    struct RouteEnvironment: Decodable {
        let slot_utc: String?
        let daylight: Bool?
        let sun_elevation_deg: Double?
        let sampling_model: String?
        let sample_spacing_m: Double?
        let wind_height_agl_m: Double?
        let shortest_distance_m: Double?
        let selected_alternative: Bool?
        let candidate_count_evaluated: Int?
        let candidate_search_limited: Bool?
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

    }

    struct RouteProperties: Decodable {
        let distance_m: Double?
        let estimated_duration_s: Double?
        let target_distance_m: Double?
        let start_snap_m: Double?
        let end_snap_m: Double?
        let environment: RouteEnvironment?
    }

    struct RouteGeometry: Decodable {
        let type: String?
        /// GeoJSON なので **経度,緯度** の順
        let coordinates: [[Double]]
    }

    struct RouteFeature: Decodable {
        let geometry: RouteGeometry
        let properties: RouteProperties
    }

    /// `one_way` のときの行き先候補（最大6件・順位つき）
    struct ExploreLandmark: Decodable {
        let id: String?
        let name: String?
        let category: String?
        let coordinate: [Double]?        // **経度, 緯度**
        let distance_m: Double?
        let distance_delta_m: Double?

        var coordinate2D: CLLocationCoordinate2D? {
            guard let c = coordinate, c.count >= 2 else { return nil }
            return .init(latitude: c[1], longitude: c[0])
        }
    }

    /// 出どころ。**実物は文字列ではなくオブジェクト**
    /// （`{"name":"OpenStreetMap","extract":"Geofabrik Kantō",...}`）。
    /// `String?` で受けると `typeMismatch` で**応答まるごと読めなくなる**（2026-11-29 に踏んだ）。
    /// 文字列で返す経路（ロールバック時）もあり得るので両方受ける。
    struct SourceInfo: Decodable {
        let name: String?
        let extract: String?
        let snapshot_date: String?
        let license: String?
        let attribution_url: String?

        init(from decoder: Decoder) throws {
            if let s = try? decoder.singleValueContainer().decode(String.self) {
                name = s; extract = nil; snapshot_date = nil; license = nil; attribution_url = nil
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            extract = try c.decodeIfPresent(String.self, forKey: .extract)
            snapshot_date = try c.decodeIfPresent(String.self, forKey: .snapshot_date)
            license = try c.decodeIfPresent(String.self, forKey: .license)
            attribution_url = try c.decodeIfPresent(String.self, forKey: .attribution_url)
        }
        enum CodingKeys: String, CodingKey {
            case name, extract, snapshot_date, license, attribution_url
        }
        var label: String { [name, extract].compactMap { $0 }.joined(separator: " / ") }
    }

    struct WalkingRoute: Decodable {
        let features: [RouteFeature]
        let profile: String?
        let attribution: String?
        let source: SourceInfo?
        // explore のときだけ入る
        let mode: String?
        let seed: UInt32?
        let landmarks: [ExploreLandmark]?
        let destination_selection: String?

        var coordinates: [CLLocationCoordinate2D] {
            (features.first?.geometry.coordinates ?? []).compactMap {
                $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil
            }
        }
        var properties: RouteProperties? { features.first?.properties }
    }

    enum WalkingProfile: String {
        case walking, shade, shade_wind
        /// 環境プロファイルか（slot を付けられるのはこちらだけ）
        var isEnvironmental: Bool { self != .walking }
    }

    /// 歩行経路1本。
    ///
    /// 罠: `profile=walking` に `slot` を付けると **400 invalid_walking_profile**。
    /// ここで弾くので、呼ぶ側は slot をいつ渡してもよい。
    static func walkingRoute(from: CLLocationCoordinate2D,
                             to: CLLocationCoordinate2D,
                             profile: WalkingProfile = .shade,
                             slot: String? = nil) async throws -> WalkingRoute {
        var items = [
            URLQueryItem(name: "from_lat", value: deg(from.latitude)),
            URLQueryItem(name: "from_lon", value: deg(from.longitude)),
            URLQueryItem(name: "to_lat", value: deg(to.latitude)),
            URLQueryItem(name: "to_lon", value: deg(to.longitude)),
            URLQueryItem(name: "profile", value: profile.rawValue),
        ]
        if profile.isEnvironmental, let slot { items.append(URLQueryItem(name: "slot", value: slot)) }
        return try await getJSON(WalkingRoute.self, path: "/v1/routes/walking", items: items,
                                 timeout: profile.isEnvironmental ? slowTimeout : timeout)
    }

    // MARK: - /v1/routes/walking/explore

    enum ExploreMode: String, CaseIterable, Identifiable {
        case one_way, loop
        var id: String { rawValue }
        var label: String { self == .loop ? "ぐるっと一周" : "片道" }
    }

    /// 1点から散歩を作る。`distance_m` は 100〜5000 の整数。
    /// `seed` を控えておけば同じ散歩をもう一度出せる。
    static func explore(from: CLLocationCoordinate2D, distanceM: Int,
                        mode: ExploreMode = .one_way, seed: UInt32? = nil,
                        onProgress: (@MainActor (ExploreJobStatus) -> Void)? = nil) async throws -> WalkingRoute {
        guard (100...5000).contains(distanceM) else {
            throw Failure.unsupported("距離は 100〜5000m です")
        }
        var items = [
            URLQueryItem(name: "from_lat", value: deg(from.latitude)),
            URLQueryItem(name: "from_lon", value: deg(from.longitude)),
            URLQueryItem(name: "distance_m", value: String(distanceM)),
            URLQueryItem(name: "mode", value: mode.rawValue),
        ]
        if let seed { items.append(URLQueryItem(name: "seed", value: String(seed))) }
        if mode == .loop { return try await runLoopJob(items: items, onProgress: onProgress) }
        return try await getJSON(WalkingRoute.self, path: "/v1/routes/walking/explore", items: items,
                                 timeout: slowTimeout)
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
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            // サーバ証明書は私設CA。端末に入れてもらう代わりに**同梱CAを信頼の起点に足して**
            // 普通に検証する（鎖もホスト名も確かめる。検証は切っていない）。
            guard space.host.caseInsensitiveCompare(host) == .orderedSame else {
                Perf.log("ホスト違いで切りました: \(space.host)")
                completionHandler(.cancelAuthenticationChallenge, nil); return
            }
            guard let trust = space.serverTrust else {
                Perf.log("serverTrust が取れません")
                completionHandler(.cancelAuthenticationChallenge, nil); return
            }
            guard let cred = RegionalBundledCredentials.evaluate(trust, host: space.host) else {
                completionHandler(.cancelAuthenticationChallenge, nil); return
            }
            Perf.log("サーバ証明書OK（同梱CAで通りました）")
            completionHandler(.useCredential, cred)
            return
        }
        guard space.authenticationMethod == NSURLAuthenticationMethodClientCertificate else {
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
