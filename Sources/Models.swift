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
    /// 13時の時点でその地点が日陰か（コース生成側の基準値）
    let shaded_at_13: Bool?

    var id: String { "\(name)-\(lat)-\(lon)" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    static func == (l: Spot, r: Spot) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// 散歩コース1本。
struct Course: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    /// コースの紹介文（ある時だけ）
    let summary: String?
    let distance_m: Int
    let duration_min: Int
    /// データ提供側が付けた基準の日陰率（0〜1）。画面では時刻ごとの実測値を優先する。
    let shade_ratio: Double?
    /// [[lat, lon], ...]
    let polyline: [[Double]]
    let spots: [Spot]

    // --- API から来たときだけ入る ---
    /// その時刻の実測の日陰率（歩道の幅を見た「日陰側を選んで歩ける割合」）
    let shade_ratio_now: Double?
    /// 中心線だけで見た厳しい方の値
    let shade_ratio_centerline_now: Double?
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

    /// 同じコースを指しているか（API 側のデータが古いまま残っていないかの確認に使う）。
    /// id が同じでも距離と点の数が違えば、それは別物＝古い配信とみなす。
    func describesSameRoute(as other: Course) -> Bool {
        id == other.id && distance_m == other.distance_m && polyline.count == other.polyline.count
    }

    /// 手元のコースに、API が出した「いまの日陰」だけを重ねたもの。
    /// 名前・紹介文・経路・スポットは手元の（新しい）ものを必ず残す。
    func overlayingShade(from api: Course) -> Course {
        Course(id: id, name: name, summary: summary, distance_m: distance_m,
               duration_min: duration_min, shade_ratio: shade_ratio,
               polyline: polyline, spots: spots,
               shade_ratio_now: api.shade_ratio_now,
               shade_ratio_centerline_now: api.shade_ratio_centerline_now,
               shade_points: api.shade_points,
               distance_from_you_m: api.distance_from_you_m,
               rank: api.rank)
    }
}

/// 写真1枚ぶんのクレジット（Wikimedia Commons 由来）
struct PhotoCredit: Decodable {
    let author: String?
    let license: String?
    let license_url: String?
    let page: String?
    let commons_file: String?
}

struct CourseFile: Decodable {
    let courses: [Course]
    let attribution: String?
    let photo_credits: [String: PhotoCredit]?
    let generated_at: String?
}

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
