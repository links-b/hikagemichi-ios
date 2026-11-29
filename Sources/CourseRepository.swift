import Foundation

/// データの入口はここ1箇所だけ。
/// 起動時は同梱 JSON（オフラインでも必ず動く）。そのうえで API を叩き、
/// 2秒で返ってきたら差し替える。エンドポイントは `API.base` の定数1つ。
final class CourseRepository {
    static let shared = CourseRepository()

    private(set) var courses: [Course] = []
    /// API から取れた鮮度のよいデータを持っているか
    private(set) var isLive = false
    private(set) var buildings: [Building] = []

    private init() { loadBundled() }

    private func loadBundled() {
        courses = Self.decode(CourseFile.self, from: "courses")?.courses ?? []
        buildings = Self.decode(BuildingFile.self, from: "buildings")?.buildings ?? []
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
            courses = decoded.courses
            isLive = true
            return decoded
        } catch {
            print("[CourseRepository] API に届きません。同梱データで続けます: \(error.localizedDescription)")
            return nil
        }
    }

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * 111_320.0
        let dLon = (lon2 - lon1) * 111_320.0 * cos(lat1 * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }
}
