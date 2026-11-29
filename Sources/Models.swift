import Foundation
import CoreLocation

/// コース上の見どころ。
struct Spot: Decodable, Identifiable, Hashable {
    let name: String
    let lat: Double
    let lon: Double
    let photo: String?
    let note: String?
    let arrive_min: Int?

    var id: String { "\(name)-\(lat)-\(lon)" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    static func == (l: Spot, r: Spot) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// 散歩コース1本。
struct Course: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let distance_m: Int
    let duration_min: Int
    /// データ提供側が付けた基準の日陰率（0〜1）。画面では時刻ごとの実測値を優先する。
    let shade_ratio: Double?
    /// [[lat, lon], ...]
    let polyline: [[Double]]
    let spots: [Spot]

    // --- API から来たときだけ入る ---
    /// その時刻の実測の日陰率
    let shade_ratio_now: Double?
    /// 25m 間隔のルート上の点。日陰かどうかで線を塗り分ける
    let shade_points: [ShadePoint]?
    let distance_from_you_m: Double?
    let rank: Int?

    var coordinates: [CLLocationCoordinate2D] {
        polyline.compactMap { p in
            p.count >= 2 ? CLLocationCoordinate2D(latitude: p[0], longitude: p[1]) : nil
        }
    }

    var start: CLLocationCoordinate2D? { coordinates.first }

    static func == (l: Course, r: Course) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct CourseFile: Decodable { let courses: [Course] }

/// ルート上の1点が日陰か日向か
struct ShadePoint: Decodable {
    let lat: Double
    let lon: Double
    let shade: Bool
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

/// PLATEAU の建物。影を落とすのに必要な最小限（底面の輪郭と高さ）だけ持つ。
struct Building: Decodable {
    /// [[lat, lon], ...] 閉じていなくてよい
    let footprint: [[Double]]
    let height_m: Double
    let name: String?
}

struct BuildingFile: Decodable { let buildings: [Building] }
