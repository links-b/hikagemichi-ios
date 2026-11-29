import Foundation

/// データの入口はここ1箇所だけ。
/// 起動時は同梱 JSON（オフラインでも必ず動く）。そのうえで API を叩き、
/// 2秒で返ってきたら差し替える。エンドポイントは `API.base` の定数1つ。
final class CourseRepository {
    static let shared = CourseRepository()

    private(set) var courses: [Course] = []
    /// API から取れた鮮度のよいデータを持っているか
    private(set) var isLive = false
    /// PLATEAU LOD2 の建物（79,998 棟）。同梱のバイナリから読む。
    /// 画面に描く影も、日陰率も、これ 1 つから出す（API と別の建物を使わない）。
    ///
    /// **main では読まない。** 読み込み 12ms ＋ 空間索引 100ms は、起動直後の
    /// いちばん混んでいる所に置くと体感に出る。影を作る側（ShadowModel の
    /// バックグラウンド列）から最初に触られた時に読む。
    private var _buildingStore: BuildingStore?
    private var buildingsLoaded = false
    private let buildingsLock = NSLock()
    var buildingStore: BuildingStore? {
        buildingsLock.lock()
        defer { buildingsLock.unlock() }
        if !buildingsLoaded {
            buildingsLoaded = true
            _buildingStore = BuildingStore.loadBundled()
            buildingsCount = _buildingStore?.count
        }
        return _buildingStore
    }
    /// 出典の1行（運営の必須要件）と写真ごとのクレジット
    private(set) var attribution: String? = nil
    private(set) var photoCredits: [String: PhotoCredit] = [:]
    private(set) var buildingsSource: String? = nil
    private(set) var buildingsCount: Int? = nil

    private init() { loadBundled() }

    private func loadBundled() {
        let t0 = CFAbsoluteTimeGetCurrent()
        let file = Self.decode(CourseFile.self, from: "courses")
        courses = file?.courses ?? []
        attribution = file?.attribution
        photoCredits = file?.photo_credits ?? [:]
        Perf.log(String(format: "courses.json %.1fms (%d本)", (CFAbsoluteTimeGetCurrent() - t0) * 1000, courses.count))
        buildingsSource = "PLATEAU LOD2 2022 東京23区（同梱）"
    }

    private static func decode<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            print("[CourseRepository] \(name).json が見つかりません")
            return nil
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { print("[CourseRepository] \(name).json の読み取りに失敗: \(error)"); return nil }
    }

    /// 現在地から最初の地点が近い順。
    func rankedCourses(nearestTo lat: Double, longitude lon: Double) -> [Course] {
        courses.sorted { a, b in
            Self.meters(lat, lon, a.start?.latitude ?? 0, a.start?.longitude ?? 0)
                < Self.meters(lat, lon, b.start?.latitude ?? 0, b.start?.longitude ?? 0)
        }
    }

    /// まず API を叩き、2秒で返らない・失敗したら同梱 JSON のまま続ける。
    /// 返り値は「API から取れたか」。
    @discardableResult
    func refreshFromAPI(lat: Double, lon: Double, at date: Date?) async -> CoursesResponse? {
        let url = API.coursesURL(lat: lat, lon: lon, at: date)
        var req = URLRequest(url: url)
        req.timeoutInterval = API.timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                print("[CourseRepository] API が \((resp as? HTTPURLResponse)?.statusCode ?? -1) を返しました。同梱データで続けます")
                return nil
            }
            let decoded = try JSONDecoder().decode(CoursesResponse.self, from: data)
            guard !decoded.courses.isEmpty else { return nil }
            courses = merge(api: decoded.courses)
            if let a = decoded.attribution { attribution = a }
            if let pc = decoded.photo_credits, !pc.isEmpty { photoCredits = pc }
            buildingsSource = decoded.buildings_source
            buildingsCount = decoded.buildings_count
            isLive = true
            return decoded
        } catch {
            print("[CourseRepository] API に届きません。同梱データで続けます: \(error.localizedDescription)")
            return nil
        }
    }

    /// API のデータが古い配信のままだと、手元の新しいコースを壊してしまう。
    /// 「同じ経路だと確認できたコースだけ」日陰の値を受け取り、それ以外は手元のまま。
    private func merge(api: [Course]) -> [Course] {
        let byID = Dictionary(uniqueKeysWithValues: api.map { ($0.id, $0) })
        var stale = 0
        var merged = courses.map { local -> Course in
            guard let remote = byID[local.id] else { return local }
            guard local.describesSameRoute(as: remote) else { stale += 1; return local }
            return local.overlayingShade(from: remote)
        }
        // 手元に無いコースが API にあれば足す（将来コースが増えたとき用）
        let known = Set(courses.map(\.id))
        merged.append(contentsOf: api.filter { !known.contains($0.id) })
        if stale > 0 {
            print("[CourseRepository] API のコース \(stale) 本が手元のデータと噛み合いません（配信が古い可能性）。その分は端末のデータで描きます")
        }
        return merged
    }

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * 111_320.0
        let dLon = (lon2 - lon1) * 111_320.0 * cos(lat1 * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }
}
