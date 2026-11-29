import Foundation

/// データの入口はここ1箇所だけ。
/// いまはアプリに同梱した JSON を読む（起動直後からオフラインで動く）。
/// 後から S3/CloudFront に差し替えるときは `remoteBase` を入れるだけで、
/// 画面側のコードは1行も変えずに済む。
final class CourseRepository {
    static let shared = CourseRepository()

    /// 例: URL(string: "https://d111111abcdef8.cloudfront.net/v1")
    /// nil のあいだは同梱 JSON のみを使う。
    var remoteBase: URL? = nil

    private(set) var courses: [Course] = []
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
    func courses(nearestTo lat: Double, lon: Double) -> [Course] {
        courses.sorted { a, b in
            Self.meters(lat, lon, a.start?.latitude ?? 0, a.start?.longitude ?? 0)
                < Self.meters(lat, lon, b.start?.latitude ?? 0, b.start?.longitude ?? 0)
        }
    }

    /// 後から差し替える用。remoteBase が入っていれば取りに行き、失敗したら同梱のまま返す。
    func refreshFromRemoteIfAvailable() async {
        guard let base = remoteBase else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("courses.json"))
            let decoded = try JSONDecoder().decode(CourseFile.self, from: data)
            if !decoded.courses.isEmpty { courses = decoded.courses }
        } catch {
            print("[CourseRepository] 遠隔の取得に失敗。同梱データを使います: \(error)")
        }
    }

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * 111_320.0
        let dLon = (lon2 - lon1) * 111_320.0 * cos(lat1 * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }
}
