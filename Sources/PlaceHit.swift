import Foundation
import CoreLocation

/// 目的地の候補1件。
///
/// 2026-11-29 13:19 までは端末に 6,263 件の索引を持って自分で検索していたが、
/// **検索はチームAPI（`/v1/places/search`）だけ**に寄せた。この型は残っている
/// （同梱コースのスポットを行き先として渡す時にも使うため）。
struct PlaceHit: Identifiable, Hashable {
    let name: String
    /// 種別（`category` / `place_type`）。無ければ空
    let kind: String
    /// 所属（住所など）
    let facility: String?
    let coordinate: CLLocationCoordinate2D
    /// 現在地からの直線距離（m）。サーバが `distance_m` を返さない時はこちらで出す
    var distanceM: Double?
    /// どこから来た候補か
    let origin: Origin

    enum Origin: String {
        /// チームAPI の検索結果
        case regional
        /// 同梱データ（散歩コースのスポット。検索では使わない）
        case bundled
        var label: String { self == .regional ? "チームAPI" : "端末のデータ" }
    }

    var id: String { "\(origin.rawValue)-\(name)-\(coordinate.latitude)-\(coordinate.longitude)" }

    static func == (l: PlaceHit, r: PlaceHit) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// 画面の2行目。「カフェ・東京都港区…・320m」
    var detailLine: String {
        var parts: [String] = []
        if !kind.isEmpty { parts.append(kind) }
        if let facility, !facility.isEmpty, facility != name { parts.append(facility) }
        if let d = distanceM { parts.append(Fmt.meters(d)) }
        return parts.joined(separator: "・")
    }
}
