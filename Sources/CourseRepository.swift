import Foundation

/// データの入口はここ1箇所だけ。**同梱 JSON だけ**で成り立つ
/// （2026-11-29 に自前 AWS の `/v1/courses` を閉じたので、取りに行く先はもう無い。
/// 外に出るのはチームの `RegionalAPI` だけで、そちらは `RegionalPlanner` が扱う）。
final class CourseRepository {
    static let shared = CourseRepository()

    private(set) var courses: [Course] = []
    /// もう外から取り直さない（同梱データが正）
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

    /// コースの写真が11枚そろっているか数える（欠けたまま進めないため）。
    /// 返り値は (そろっている枚数, 足りないファイル名)。
    func auditPhotos() -> (found: Int, missing: [String]) {
        var names: [String] = []
        for c in courses {
            for sp in c.spots {
                if let p = sp.photo, !p.isEmpty, !names.contains(p) { names.append(p) }
            }
        }
        return BundledPhoto.audit(expected: names)
    }

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * 111_320.0
        let dLon = (lon2 - lon1) * 111_320.0 * cos(lat1 * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }
}
